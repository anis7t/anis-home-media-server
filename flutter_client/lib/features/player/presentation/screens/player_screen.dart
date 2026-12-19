import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../core/api/api_client.dart';
import '../../../../core/api/api_endpoints.dart';
import '../../../../core/device/data/device_capability_service.dart';
import '../../../../core/storage/settings_service.dart';
import '../../../cast/presentation/controllers/cast_controller.dart';
import '../../../cast/presentation/widgets/cast_device_sheet.dart';
import '../../../connection/presentation/controllers/connection_controller.dart';
import '../controllers/playback_progress_reporter.dart';
import '../../domain/playback_mode.dart';
import '../../domain/player_controller_interface.dart';
import '../../domain/player_overlay_status.dart';
import '../../domain/seek_preview_controller.dart';
import '../../domain/subtitle_settings.dart';
import '../../domain/tv_player_focus.dart';
import '../../data/media_kit_player_adapter.dart';
import '../../data/media_volume_service.dart';
import '../../data/player_media_resolver.dart';
import '../../data/screen_brightness_service.dart';
import '../widgets/double_tap_seek_detector.dart';
import '../widgets/playback_speed_sheet.dart';
import '../widgets/player_cast_bar.dart';
import '../widgets/player_controls_overlay.dart';
import '../widgets/player_details_panel.dart';
import '../widgets/player_error_card.dart';
import '../widgets/player_hud_toast.dart';
import '../widgets/player_key_dispatcher.dart';
import '../widgets/player_loading_indicator.dart';
import '../widgets/player_settings_sheet.dart';
import '../widgets/player_subtitle_overlay.dart';
import '../widgets/player_surface.dart';
import '../widgets/quality_selector_sheet.dart';
import '../widgets/track_selector_sheet.dart';

export '../../domain/player_overlay_status.dart';
export '../../domain/tv_player_focus.dart';

/// Production player screen for Phase 3.
///
/// Features video rendering, responsive Android/touch controls, seek-bar timeline
/// with debounced seek-preview thumbnails, double-tap ±10s seeking, playback speed selection,
/// audio and subtitle stream selectors, Android system back handling, and fullscreen.
class PlayerScreen extends ConsumerStatefulWidget {
  final String mediaUrl;
  final String title;
  final String? subtitle;
  final Duration? startPosition;
  final String? externalSubtitleUrl;
  final String? deviceId;
  final String? mediaFilename;
  final String backLabel;
  final PlayerControllerInterface? customController;
  final Dio? customDio;
  final ScreenBrightnessService? customBrightness;
  final MediaVolumeService? customMediaVolume;

  const PlayerScreen({
    super.key,
    required this.mediaUrl,
    required this.title,
    this.subtitle,
    this.startPosition,
    this.externalSubtitleUrl,
    this.deviceId,
    this.mediaFilename,
    this.backLabel = 'Back',
    this.customController,
    this.customDio,
    this.customBrightness,
    this.customMediaVolume,
  });

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WidgetsBindingObserver {
  late final PlayerControllerInterface _controller;
  late final bool _ownsController;
  VideoController? _videoController;

  final List<StreamSubscription> _subscriptions = [];

  PlayerPlaybackState _state = PlayerPlaybackState.idle;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isBuffering = false;
  double _volume = 100.0;
  double _lastPreMuteVolume = 100.0;

  // Vertical-swipe gestures: the left half of the surface drives brightness,
  // the right half volume. Values are captured at drag start so the mapping
  // stays absolute no matter how many updates arrive.
  late final ScreenBrightnessService _brightnessService =
      widget.customBrightness ?? ScreenBrightnessService();
  late final MediaVolumeService _mediaVolume =
      widget.customMediaVolume ?? MediaVolumeService();

  /// Mirror of the system media volume (0-100) - the level the user hears.
  double _systemVolume = 50.0;
  double _brightness = 0.5;
  double _dragStartVolume = 100.0;
  double _dragStartBrightness = 0.5;
  bool _isFullscreen = false;
  double _rate = 1.0;

  // Track state
  PlayerTrackInfo _trackInfo = const PlayerTrackInfo();
  List<PlayerSubtitleTrack> _sidecarSubtitles = [];
  List<String> _subtitleLines = const [];
  bool _userSelectedSubtitleThisSession = false;

  // In-player coordinated overlay status
  PlaybackOverlayType _overlayType = PlaybackOverlayType.none;
  String? _hudMessage;
  IconData? _hudIcon;
  Timer? _hudTimer;
  Timer? _seekSettleTimer;
  int _accumulatedSeekSeconds = 0;

  PlaybackOverlayStatus get _currentOverlayStatus {
    if (_overlayType == PlaybackOverlayType.seeking) {
      final sign = _accumulatedSeekSeconds >= 0
          ? '+$_accumulatedSeekSeconds'
          : '$_accumulatedSeekSeconds';
      return PlaybackOverlayStatus(
        type: PlaybackOverlayType.seeking,
        message: '$sign sec',
        icon: _accumulatedSeekSeconds >= 0
            ? Icons.fast_forward_rounded
            : Icons.fast_rewind_rounded,
      );
    }
    if (_overlayType == PlaybackOverlayType.toast && _hudMessage != null) {
      return PlaybackOverlayStatus(
        type: PlaybackOverlayType.toast,
        message: _hudMessage,
        icon: _hudIcon,
      );
    }
    final isOpening =
        _state == PlayerPlaybackState.opening ||
        (_state == PlayerPlaybackState.idle && _errorMessage == null);
    if (isOpening) {
      return const PlaybackOverlayStatus(
        type: PlaybackOverlayType.opening,
        message: 'Loading Media',
        subMessage: 'Initializing player & stream...',
      );
    }
    if (_isBuffering && !_isScrubbing && !_isDoubleTapSeeking) {
      return const PlaybackOverlayStatus(
        type: PlaybackOverlayType.buffering,
        message: 'Buffering Stream',
        subMessage: 'Filling playback buffer...',
      );
    }
    return PlaybackOverlayStatus.none;
  }

  bool _controlsVisible = true;
  Timer? _autoHideTimer;
  // Casting: the server owns discovery and control, this only polls the state.
  Timer? _castPollTimer;
  String? _errorMessage;

  // Double-tap seek state
  bool _isDoubleTapSeeking = false;
  Timer? _doubleTapSeekTimer;

  // Aspect ratio state
  BoxFit _videoFit = BoxFit.contain;

  // TMDb & media metadata
  Map<String, dynamic>? _movieMeta;
  CancelToken? _metaCancelToken;

  /// Writes the resume point back to the server (`POST /api/progress`).
  PlaybackProgressReporter? _progress;

  /// Authoritative playback mode reported by the server's `/api/media-info`
  /// (`direct_play`). Never derived from the URL, filename, codec or subtitle.
  PlaybackMode _playbackMode = PlaybackMode.unknown;

  /// Quality ladder resolved dynamically from backend `/api/media-info`.
  List<QualityOption> _qualityLadder = [];
  String _selectedQuality = 'auto';

  // Seek preview & scrubbing state
  late final SeekPreviewController _seekPreviewController;
  PreviewUrlResolver? _previewUrlResolver;
  Map<String, dynamic>? _previewMeta;
  CancelToken? _previewCancelToken;
  CancelToken? _subtitlesCancelToken;
  bool _isScrubbing = false;

  // D-pad hold-seek state (TV)
  int _dpadHoldCount = 0;
  Timer? _dpadHoldTimer;
  bool _dpadHoldTriggered = false;

  // TV D-pad timeline scrubbing state
  bool _isDpadScrubbing = false;
  Duration? _dpadScrubPosition;
  Timer? _dpadScrubCommitTimer;
  Timer? _dpadScrubInactivityTimer;
  bool _backHandledByKeyEvent = false;

  final FocusNode _keyboardFocusNode = FocusNode();

  // 10-foot TV navigation state
  TvPlayerFocusZone _tvFocusZone = TvPlayerFocusZone.timeline;
  int _tvFocusedControlIndex = 1; // Default to Play/Pause
  static const int _tvControlCount = 7;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardwareKeyEvent);

    if (widget.customController != null) {
      _controller = widget.customController!;
      _ownsController = false;
      if (_controller is MediaKitPlayerAdapter) {
        _videoController = _controller.videoController;
      }
    } else {
      final adapter = MediaKitPlayerAdapter();
      _controller = adapter;
      _videoController = adapter.videoController;
      _ownsController = true;
    }

    _volume = _controller.volume > 0 ? _controller.volume : 100.0;
    _lastPreMuteVolume = _volume;
    _rate = _controller.rate > 0 ? _controller.rate : 1.0;
    _trackInfo = _controller.trackInfo;
    _subtitleLines = _controller.currentSubtitle;

    // Initialize canonical SeekPreviewController
    _seekPreviewController = SeekPreviewController(
      debounceDuration: const Duration(milliseconds: 80),
      urlResolver: (int frameIndex, int sequenceId) async {
        if (_previewUrlResolver != null) {
          return await _previewUrlResolver!(frameIndex, sequenceId);
        }
        final filename = _resolveFilename();
        final serverOrigin = _apiServerOrigin();
        if (filename != null && serverOrigin != null) {
          final thumbStr = frameIndex.toString().padLeft(5, '0');
          final enc = Uri.encodeComponent(filename);
          return '$serverOrigin/seek-preview/$enc/thumb_$thumbStr.jpg';
        }
        return '';
      },
      onStateChanged: (state) {
        if (mounted) setState(() {});
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _keyboardFocusNode.requestFocus();
      }
    });

    WidgetsBinding.instance.addObserver(this);

    // Captured now: the reporter's flush also runs from dispose(), where `ref`
    // is no longer usable.
    final identity = ref.read(deviceIdentityServiceProvider);
    // Resolved in the background so no save ever waits on it: the device id only
    // feeds watch history, and a test's platform channel never answers - awaiting
    // it there would stall the POST entirely.
    String? deviceId;
    identity.getOrCreateDeviceId().then((id) => deviceId = id, onError: (_) {});

    // Persist through the same authenticated API client used by the library so
    // progress writes and reads resolve to the same account and device.
    _progress = PlaybackProgressReporter(
      save: (position, duration) async {
        final filename = _resolveFilename();
        final origin = _apiServerOrigin();
        if (filename == null || filename.isEmpty || origin == null) return;
        // Use the shared authenticated client so its interceptor attaches the
        // session cookie and persistent device ID. Tests can still inject a
        // custom Dio instance.
        final client = _apiDio();
        final effectiveDeviceId = deviceId ?? widget.deviceId;
        try {
          await client.post(
            '$origin${ApiEndpoints.progress}',
            data: {
              'filename': filename,
              'position': position.inMilliseconds / 1000,
              'duration': duration.inMilliseconds / 1000,
            },
            options: Options(
              headers: effectiveDeviceId == null
                  ? null
                  : {'X-Device-Id': effectiveDeviceId},
              validateStatus: (status) => status != null && status < 500,
            ),
          );
        } catch (_) {
          // progress is best-effort: a failed save must never disturb playback
        }
      },
    );

    _listenToStreams();
    _bootstrap();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _keyboardFocusNode.requestFocus();
      }
    });
  }

  void _listenToStreams() {
    _subscriptions.add(
      _controller.stateStream.listen((s) {
        if (!mounted) return;
        setState(() {
          _state = s;
          if (s == PlayerPlaybackState.error) {
            // Guard: If playback has already advanced or is progressing, suppress spurious error card
            if (_position > Duration.zero) {
              debugPrint(
                '[PlayerScreen] Suppressing spurious error state event during active stream at $_position',
              );
              _errorMessage = null;
            } else {
              _errorMessage = 'Failed to load media or decode stream.';
            }
          } else if (s == PlayerPlaybackState.playing) {
            _errorMessage = null;
            if (!_isScrubbing) {
              _resetAutoHideTimer();
            }
            _keyboardFocusNode.requestFocus();
          } else if (s == PlayerPlaybackState.paused) {
            _cancelAutoHideTimer();
            _controlsVisible = true;
            _progress?.onPause();
          } else if (s == PlayerPlaybackState.completed) {
            _progress?.onEnded();
          }
        });
      }),
    );

    _subscriptions.add(
      _controller.positionStream.listen((p) {
        if (!mounted) return;
        _progress?.onPosition(p, _duration);
        // Do not snap back during user scrubbing gestures
        if (!_isScrubbing) {
          setState(() {
            _position = p;
            if (_errorMessage != null && p > Duration.zero) {
              debugPrint(
                '[PlayerScreen] Auto-dismissing error popup because playback is advancing at $p',
              );
              _errorMessage = null;
              if (_state == PlayerPlaybackState.error) {
                _state = PlayerPlaybackState.playing;
              }
            }
          });
        }
      }),
    );

    _subscriptions.add(
      _controller.durationStream.listen((d) {
        if (!mounted) return;
        if (d > Duration.zero) {
          setState(() => _duration = d);
        }
      }),
    );

    _subscriptions.add(
      _controller.bufferingStream.listen((b) {
        if (!mounted) return;
        setState(() => _isBuffering = b);
      }),
    );

    _subscriptions.add(
      _controller.tracksStream.listen((t) {
        if (!mounted) return;
        setState(() => _trackInfo = t);
      }),
    );

    _subscriptions.add(
      _controller.subtitleStream.listen((lines) {
        if (!mounted) return;
        setState(() => _subtitleLines = lines);
      }),
    );
  }

  String? _effectiveMediaUrl;
  String? _effectiveServerOrigin;

  /// Origin resolved for API calls / HLS URLs once the saved server is known.
  String? _resolvedApiOrigin;

  String? _resolveFilename() => PlayerMediaResolver.resolveFilename(
    _effectiveMediaUrl ?? widget.mediaUrl,
    widget.mediaFilename,
  );

  Future<String> _resolveEffectiveMediaUrl() async {
    if (widget.customController != null) {
      return widget.mediaUrl;
    }
    String? activeUrl;
    try {
      activeUrl = ref.read(connectionControllerProvider).serverUrl;
    } catch (_) {}
    String? savedUrl;
    try {
      savedUrl = await ref.read(settingsServiceProvider).getServerBaseUrl();
    } catch (_) {}
    return PlayerMediaResolver.resolveEffectiveMediaUrl(
      rawMediaUrl: widget.mediaUrl,
      hasCustomController: false,
      activeConnectionServerUrl: activeUrl,
      savedSettingsServerUrl: savedUrl,
    );
  }

  String? _resolveServerOrigin() {
    String? activeUrl;
    try {
      activeUrl = ref.read(connectionControllerProvider).serverUrl;
    } catch (_) {}
    return PlayerMediaResolver.resolveServerOrigin(
      effectiveServerOrigin: _effectiveServerOrigin,
      effectiveMediaUrl: _effectiveMediaUrl,
      rawMediaUrl: widget.mediaUrl,
      activeConnectionServerUrl: activeUrl,
    );
  }

  Future<void> _loadPreviewMeta() async {
    setState(() => _previewMeta = null);
    if (widget.customController != null && widget.customDio == null) return;
    try {
      final filename = _resolveFilename();
      final serverOrigin = _apiServerOrigin();
      if (filename == null || serverOrigin == null) return;

      _previewCancelToken?.cancel();
      _previewCancelToken = CancelToken();

      final data = await PlayerMediaResolver.loadPreviewMeta(
        dio: _apiDio(),
        serverOrigin: serverOrigin,
        filename: filename,
        cancelToken: _previewCancelToken,
      );
      if (!mounted) return;
      if (data != null) {
        setState(() {
          _previewMeta = data;
          final template = data['url_template'] as String?;
          final baseUrl = data['base_url'] as String?;
          _previewUrlResolver = (frameIndex, sequenceId) async {
            final thumbStr = frameIndex.toString().padLeft(5, '0');
            if (template != null) {
              return '$serverOrigin${template.replaceAll('{frame}', frameIndex.toString()).replaceAll('{seq}', sequenceId.toString())}';
            } else if (baseUrl != null) {
              final cleanBase = baseUrl.startsWith('/') ? baseUrl : '/$baseUrl';
              return '$serverOrigin$cleanBase/thumb_$thumbStr.jpg';
            } else {
              final enc = Uri.encodeComponent(filename);
              return '$serverOrigin/seek-preview/$enc/thumb_$thumbStr.jpg';
            }
          };
        });
      }
    } catch (_) {}
  }

  /// Combines native container subtitle tracks with server-discovered tracks,
  /// deduplicating server `embed:<idx>` entries whenever libmpv already exposed
  /// native embedded tracks from the container.
  List<PlayerSubtitleTrack> _buildCombinedSubtitleTracks([
    List<PlayerSubtitleTrack>? sidecarsOverride,
  ]) {
    final sidecars = sidecarsOverride ?? _sidecarSubtitles;
    final combined = <PlayerSubtitleTrack>[];
    final seenIds = <String>{};
    final seenUris = <String>{};

    bool hasNativeEmbedded = false;
    for (final t in _trackInfo.subtitleTracks) {
      if (t.id != 'no' && t.id != 'auto' && !t.isExternal) {
        hasNativeEmbedded = true;
      }
      final idKey = t.id.trim().toLowerCase();
      if (seenIds.add(idKey)) {
        combined.add(t);
        final uriKey = t.effectiveUri?.trim().toLowerCase();
        if (uriKey != null && uriKey.isNotEmpty) {
          seenUris.add(uriKey);
        }
      }
    }

    for (final s in sidecars) {
      // Avoid duplicating embedded container tracks on Direct Play when libmpv
      // already provides them natively. On HLS streams (where native embedded
      // tracks are absent), server-extracted `embed:<idx>` entries are kept.
      if (s.isServerEmbedded && hasNativeEmbedded) {
        continue;
      }
      final idKey = s.id.trim().toLowerCase();
      final uriKey = s.effectiveUri?.trim().toLowerCase();
      if (uriKey != null && uriKey.isNotEmpty && seenUris.contains(uriKey)) {
        continue;
      }
      if (seenIds.add(idKey)) {
        combined.add(s);
        if (uriKey != null && uriKey.isNotEmpty) {
          seenUris.add(uriKey);
        }
      }
    }

    return combined;
  }

  Future<List<PlayerSubtitleTrack>> _fetchSidecarSubtitlesList() async {
    if (widget.customController != null && widget.customDio == null) {
      return const [];
    }
    try {
      final filename = _resolveFilename();
      final serverOrigin = _apiServerOrigin();
      if (filename == null || serverOrigin == null) return const [];

      _subtitlesCancelToken?.cancel();
      _subtitlesCancelToken = CancelToken();

      final sidecars = await PlayerMediaResolver.fetchSidecarSubtitles(
        dio: _apiDio(),
        serverOrigin: serverOrigin,
        filename: filename,
        cancelToken: _subtitlesCancelToken,
      );
      if (!mounted) return const [];
      setState(() => _sidecarSubtitles = sidecars);
      return sidecars;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _applyInitialSubtitlePreference(
    Future<List<PlayerSubtitleTrack>> sidecarsFuture,
  ) async {
    final sidecars = await sidecarsFuture;
    if (!mounted || _userSelectedSubtitleThisSession) return;

    await ref.read(subtitleSettingsProvider.notifier).ensureLoaded();
    if (!mounted || _userSelectedSubtitleThisSession) return;

    final subPrefs = ref.read(subtitleSettingsProvider);
    final filename = _resolveFilename();

    // 1. Respect persisted Off preference — never override with defaultSidecar.
    if (!subPrefs.subtitlesEnabled) {
      if (_trackInfo.currentSubtitleTrack.id != 'no') {
        await _controller.setSubtitleTrack(PlayerSubtitleTrack.no);
      }
      return;
    }

    final combined = _buildCombinedSubtitleTracks(sidecars);

    // 2. Restore saved per-movie track ID if present in available tracks.
    final savedId = subPrefs.savedTrackIdFor(filename);
    if (savedId != null && savedId.isNotEmpty) {
      final savedMatch = combined
          .where((t) => t.id == savedId || t.effectiveUri == savedId)
          .firstOrNull;
      if (savedMatch != null) {
        await _controller.setSubtitleTrack(savedMatch);
        return;
      }
    }

    // 3. If an explicit external subtitle URL was passed into PlayerScreen, keep it.
    if (widget.externalSubtitleUrl != null &&
        widget.externalSubtitleUrl!.isNotEmpty) {
      return;
    }

    // 4. Only auto-activate when track is currently unselected/auto, and reject forced tracks.
    final currentId = _trackInfo.currentSubtitleTrack.id;
    final canAutoSelect =
        currentId == 'auto' || currentId == 'no' || currentId.isEmpty;
    if (!canAutoSelect) return;

    final preferred = MediaKitPlayerAdapter.pickBestNonForcedTrack(combined);
    if (preferred != null) {
      await _controller.setSubtitleTrack(preferred);
    }
  }

  Future<void> _loadMovieMeta() async {
    if (widget.customController != null && widget.customDio == null) return;
    try {
      final filename = _resolveFilename();
      final serverOrigin = _apiServerOrigin();
      if (filename == null || serverOrigin == null) return;

      _metaCancelToken?.cancel();
      _metaCancelToken = CancelToken();

      final meta = await PlayerMediaResolver.loadMovieMeta(
        dio: _apiDio(),
        serverOrigin: serverOrigin,
        filename: filename,
        cancelToken: _metaCancelToken,
        onModeResolved: (mode) {
          if (mounted) setState(() => _playbackMode = mode);
        },
        onOverviewResolved: (meta) {
          if (mounted) setState(() => _movieMeta = meta);
        },
        onQualityLadderResolved: (ladder) {
          if (mounted) setState(() => _qualityLadder = ladder);
        },
      );

      debugPrint(
        '[Player] media-info probe: http=200 direct_play=${meta['direct_play']} ($serverOrigin/api/media-info/$filename)',
      );

      if (mounted) {
        setState(() {
          _playbackMode = PlaybackMode.fromDirectPlay(meta['direct_play']);
          if (meta.isNotEmpty) {
            _movieMeta = meta;
          }
        });
      }
    } catch (e) {
      debugPrint(
        '[Player] media-info probe failed for ${_resolveFilename()} @ ${_apiServerOrigin()}: $e',
      );
    }
  }

  Future<void> _bootstrap() async {
    await _resolveAndSyncApiOrigin();
    if (!mounted) return;
    try {
      await _loadMovieMeta().timeout(const Duration(seconds: 5));
    } catch (_) {}
    if (!mounted) return;
    await _openMedia();
  }

  Future<String?> _resolveApiOrigin() async {
    final candidate = _resolveServerOrigin();
    final isLoopback =
        candidate == null ||
        candidate.contains('127.0.0.1') ||
        candidate.contains('localhost');
    if (!isLoopback) return candidate;
    if (widget.customController != null) return candidate;

    try {
      final active = ref.read(connectionControllerProvider).serverUrl;
      final activeUri = Uri.tryParse(active);
      if (active.isNotEmpty &&
          !active.contains('127.0.0.1') &&
          !active.contains('localhost') &&
          activeUri != null &&
          activeUri.hasScheme &&
          activeUri.hasAuthority) {
        return activeUri.origin;
      }
    } catch (_) {}

    try {
      final saved = await ref.read(settingsServiceProvider).getServerBaseUrl();
      final savedUri = Uri.tryParse(saved);
      if (saved.isNotEmpty &&
          !saved.contains('127.0.0.1') &&
          !saved.contains('localhost') &&
          savedUri != null &&
          savedUri.hasScheme &&
          savedUri.hasAuthority) {
        return savedUri.origin;
      }
    } catch (_) {}

    return candidate;
  }

  Future<void> _resolveAndSyncApiOrigin() async {
    final origin = await _resolveApiOrigin();
    if (origin == null || origin.isEmpty || !mounted) return;
    _resolvedApiOrigin = origin;
    try {
      final dio = _apiDio();
      if (dio.options.baseUrl != origin) {
        dio.options.baseUrl = origin;
      }
    } catch (_) {}
  }

  String? _apiServerOrigin() => _resolvedApiOrigin ?? _resolveServerOrigin();

  Dio _apiDio() => widget.customDio ?? ref.read(apiClientProvider).dio;

  bool get _isNative4k {
    final h = _movieMeta?['height'];
    final w = _movieMeta?['width'];
    if (h is num && h >= 2160) return true;
    if (w is num && w >= 3840) return true;
    return false;
  }

  String _applyAuthoritativeMode(String url) {
    if (_playbackMode != PlaybackMode.hls && _selectedQuality == 'auto') {
      return url;
    }
    final filename = _resolveFilename();
    if (filename == null || filename.isEmpty) return url;
    final origin = _apiServerOrigin();
    if (origin == null || origin.isEmpty) return url;
    return PlayerMediaResolver.resolveQualityUrl(
      serverOrigin: origin,
      filename: filename,
      quality: _selectedQuality,
      mode: _playbackMode,
      isNative4K: _isNative4k,
    );
  }

  Future<void> _openMedia() async {
    setState(() {
      _errorMessage = null;
      _state = PlayerPlaybackState.opening;
    });

    final resolvedUrl = await _resolveEffectiveMediaUrl();
    final effectiveUrl = _applyAuthoritativeMode(resolvedUrl);
    _effectiveMediaUrl = effectiveUrl;
    final effUri = Uri.tryParse(effectiveUrl);
    if (effUri != null && effUri.hasScheme && effUri.hasAuthority) {
      _effectiveServerOrigin = effUri.origin;
    }

    _loadPreviewMeta();
    final sidecarsFuture = _fetchSidecarSubtitlesList();

    try {
      String deviceId = widget.deviceId ?? 'dev_flutter_client';
      if (widget.deviceId == null) {
        try {
          deviceId = await ref
              .read(deviceIdentityServiceProvider)
              .getOrCreateDeviceId();
        } catch (_) {}
      }

      await _controller.open(
        effectiveUrl,
        headers: {'X-Device-Id': deviceId},
        startPosition: widget.startPosition,
        externalSubtitleUrl: widget.externalSubtitleUrl,
      );
      if (mounted) {
        final subPrefs = ref.read(subtitleSettingsProvider);
        unawaited(_controller.setSubtitleDelay(subPrefs.delaySeconds));
        unawaited(
          _controller.setSubtitlePosition(subPrefs.verticalPosition.mpvSubPos),
        );
        unawaited(_applyInitialSubtitlePreference(sidecarsFuture));
        _keyboardFocusNode.requestFocus();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _state = PlayerPlaybackState.error;
        _errorMessage = e.toString();
      });
    }
  }

  void _onUserInteraction() {
    if (!_keyboardFocusNode.hasFocus) {
      _keyboardFocusNode.requestFocus();
    }
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    if (_state == PlayerPlaybackState.playing && !_isScrubbing) {
      _resetAutoHideTimer();
    }
  }

  void _onSurfaceTap() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
      if (_state == PlayerPlaybackState.playing && !_isScrubbing) {
        _resetAutoHideTimer();
      }
    } else {
      _togglePlayPause();
    }
  }

  void _resetAutoHideTimer() {
    _autoHideTimer?.cancel();
    _autoHideTimer = Timer(const Duration(milliseconds: 4000), () {
      if (!mounted) return;
      if (_state == PlayerPlaybackState.playing && !_isScrubbing) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _cancelAutoHideTimer() {
    _autoHideTimer?.cancel();
  }

  void _showHudToast(String message, {IconData? icon}) {
    _hudTimer?.cancel();
    _seekSettleTimer?.cancel();
    _accumulatedSeekSeconds = 0;
    setState(() {
      _hudMessage = message;
      _hudIcon = icon;
      _overlayType = PlaybackOverlayType.toast;
    });
    _hudTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) {
        setState(() {
          if (_overlayType == PlaybackOverlayType.toast) {
            _overlayType = PlaybackOverlayType.none;
          }
        });
      }
    });
  }

  bool get _casting => ref.read(castControllerProvider).isCasting;

  Duration get _transportPosition =>
      _casting ? ref.read(castControllerProvider).position : _position;

  Duration get _transportDuration {
    if (!_casting) return _duration;
    final castDuration = ref.read(castControllerProvider).duration;
    return castDuration > Duration.zero ? castDuration : _duration;
  }

  void _sendCastSeek(Duration target) {
    _progress?.onSeek(target);
    unawaited(
      ref
          .read(castControllerProvider.notifier)
          .sendControl('seek', value: target.inMilliseconds / 1000),
    );
    if (mounted) setState(() => _position = target);
  }

  Future<void> _restart() async {
    _onUserInteraction();
    if (_casting) {
      _sendCastSeek(Duration.zero);
      _showHudToast('Restarted on ${_castName()}', icon: Icons.replay_rounded);
      return;
    }
    await _controller.seek(Duration.zero);
    _showHudToast('Restarted', icon: Icons.replay_rounded);
  }

  String _castName() =>
      ref.read(castControllerProvider).activeDevice?.name ?? 'the device';

  void _openCastSheet() {
    _onUserInteraction();
    CastDeviceSheet.show(
      context: context,
      filename: _resolveFilename(),
      position: _position > Duration.zero ? _position : null,
      onStarted: (deviceName) {
        unawaited(_controller.pause());
        _showHudToast(
          'Casting to $deviceName',
          icon: Icons.cast_connected_rounded,
        );
        _startCastPolling();
      },
    );
  }

  void _startCastPolling() {
    _castPollTimer?.cancel();
    _castPollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      final cast = ref.read(castControllerProvider);
      if (!cast.isCasting) {
        _castPollTimer?.cancel();
        return;
      }
      ref.read(castControllerProvider.notifier).pollStatus();
    });
  }

  void _openPlaybackSpeedSheet() {
    _onUserInteraction();
    PlaybackSpeedSheet.show(
      context: context,
      currentRate: _rate,
      onRateSelected: (rate) async {
        await _controller.setRate(rate);
        if (mounted) {
          setState(() => _rate = rate);
          final rateStr = rate.toStringAsFixed(
            rate.truncateToDouble() == rate ? 0 : 2,
          );
          _showHudToast('$rateStr× Speed', icon: Icons.speed_rounded);
        }
      },
    );
  }

  String get _selectedQualityBadge {
    if (_selectedQuality == 'source') return 'DIRECT';
    if (_selectedQuality == '2160p' || _selectedQuality == '4k') {
      return (_playbackMode == PlaybackMode.directPlay && _isNative4k)
          ? '4K DIRECT'
          : '4K UHD';
    }
    if (_selectedQuality == 'auto') {
      return _playbackMode == PlaybackMode.directPlay ? 'DIRECT' : 'HD';
    }
    final match = _qualityLadder
        .where((q) => q.quality == _selectedQuality)
        .firstOrNull;
    if (match != null) return match.shortBadge;
    return QualityOption.compactBadgeFor(_selectedQuality);
  }

  void _openQualitySheet() {
    _onUserInteraction();
    final hasDirectReady = _qualityLadder.any((q) => q.isDirect && q.isReady);
    final supportsDirect =
        _playbackMode == PlaybackMode.directPlay || hasDirectReady;
    QualitySelectorSheet.show(
      context: context,
      qualityLadder: _qualityLadder,
      selectedQuality: _selectedQuality,
      supportsDirectPlay: supportsDirect,
      onQualitySelected: _handleQualitySelected,
    );
  }

  Future<void> _handleQualitySelected(QualityOption option) async {
    if (_selectedQuality == option.quality) return;

    final currentPos = _transportPosition;
    final wasPlaying = _state == PlayerPlaybackState.playing;

    final isDirectSelection = option.isDirect || option.quality == 'source';
    final targetMode = isDirectSelection
        ? PlaybackMode.directPlay
        : (option.quality == 'auto' ? _playbackMode : PlaybackMode.hls);

    setState(() {
      _selectedQuality = option.quality;
      _playbackMode = targetMode;
    });

    final filename = _resolveFilename();
    final serverOrigin = _apiServerOrigin();
    if (filename == null || serverOrigin == null) return;

    final isDirect4kRouting =
        (option.quality == '2160p' || option.quality == '4k') &&
        targetMode == PlaybackMode.directPlay &&
        _isNative4k;

    // Trigger on-demand transcode start in background if tier is not cached/ready, not direct, not auto, and not direct-routed
    if (!option.isReady &&
        !option.isDirect &&
        option.quality != 'auto' &&
        !isDirect4kRouting) {
      try {
        final encoded = Uri.encodeComponent(filename);
        _showHudToast(
          'Starting ${option.label}...',
          icon: Icons.high_quality_rounded,
        );
        // Fire-and-forget transcode start request
        unawaited(
          _apiDio()
              .post(
                '$serverOrigin/api/transcode/start/$encoded',
                queryParameters: {'quality': option.quality},
              )
              .then((_) {}, onError: (_) {}),
        );
      } catch (_) {}
    }

    final newUrl = PlayerMediaResolver.resolveQualityUrl(
      serverOrigin: serverOrigin,
      filename: filename,
      quality: option.quality,
      mode: _playbackMode,
      isNative4K: _isNative4k,
    );

    _effectiveMediaUrl = newUrl;
    final toastLabel = isDirect4kRouting
        ? '4K Direct Play (Lossless)'
        : option.label;
    _showHudToast('Quality: $toastLabel', icon: Icons.high_quality_rounded);

    try {
      final previousSubtitle = _trackInfo.currentSubtitleTrack;
      await _controller.open(
        newUrl,
        startPosition: currentPos,
        play: wasPlaying,
      );
      if (mounted) {
        final subPrefs = ref.read(subtitleSettingsProvider);
        unawaited(_controller.setSubtitleDelay(subPrefs.delaySeconds));
        unawaited(
          _controller.setSubtitlePosition(subPrefs.verticalPosition.mpvSubPos),
        );
        if (_userSelectedSubtitleThisSession &&
            previousSubtitle.id.isNotEmpty &&
            previousSubtitle.id != 'auto') {
          unawaited(_controller.setSubtitleTrack(previousSubtitle));
        } else {
          unawaited(
            _applyInitialSubtitlePreference(
              _sidecarSubtitles.isNotEmpty
                  ? Future.value(_sidecarSubtitles)
                  : _fetchSidecarSubtitlesList(),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('[PlayerScreen] Failed to switch quality URL: $e');
    }
  }

  void _openSettingsSheet() {
    _onUserInteraction();
    final combinedSubtitles = _buildCombinedSubtitleTracks();

    PlayerSettingsSheet.show(
      context: context,
      currentFit: _videoFit,
      onFitSelected: _setAspectRatio,
      audioTracks: _trackInfo.audioTracks,
      currentAudioTrack: _trackInfo.currentAudioTrack,
      onAudioTrackSelected: (track) async {
        await _controller.setAudioTrack(track);
        if (mounted) {
          final label = track.title.isNotEmpty
              ? track.title
              : 'Audio ${track.id}';
          _showHudToast(label, icon: Icons.audiotrack_rounded);
        }
      },
      subtitleTracks: combinedSubtitles,
      currentSubtitleTrack: _trackInfo.currentSubtitleTrack,
      onSubtitleTrackSelected: (track) async {
        _userSelectedSubtitleThisSession = true;
        await _controller.setSubtitleTrack(track);
        unawaited(
          ref
              .read(subtitleSettingsProvider.notifier)
              .recordTrackSelection(track, filename: _resolveFilename()),
        );
        if (mounted) {
          final label = track.id == 'no' ? 'Subtitles Off' : track.title;
          _showHudToast(label, icon: Icons.subtitles_rounded);
        }
      },
      currentDecoderMode: _controller.decoderMode,
      onDecoderModeSelected: _handleDecoderModeSelected,
      title: widget.title,
      filename: _resolveFilename(),
      playbackMode: _playbackMode,
      selectedQualityLabel: _selectedQualityBadge,
      videoDimensions: _controller.dimensions,
      position: _transportPosition,
      duration: _transportDuration,
      movieMeta: _movieMeta,
    );
  }

  void _setAspectRatio(BoxFit fit) {
    _onUserInteraction();
    setState(() => _videoFit = fit);
    final label = fit == BoxFit.contain
        ? 'Aspect: Fit (Original)'
        : (fit == BoxFit.cover ? 'Aspect: Fill / Crop' : 'Aspect: Stretch');
    _showHudToast(label, icon: Icons.aspect_ratio_rounded);
  }

  Future<void> _handleDecoderModeSelected(DecoderMode mode) async {
    if (_controller.decoderMode == mode) return;
    await _controller.setDecoderMode(mode);
    if (mounted) {
      _showHudToast(
        'Decoder: ${mode.settingsBadge}',
        icon: Icons.memory_rounded,
      );
      setState(() {});
    }
  }

  void _openAudioTrackSheet() {
    _onUserInteraction();
    AudioTrackSheet.show(
      context: context,
      tracks: _trackInfo.audioTracks,
      currentTrack: _trackInfo.currentAudioTrack,
      onTrackSelected: (track) async {
        await _controller.setAudioTrack(track);
        if (mounted) {
          final label = track.title.isNotEmpty
              ? track.title
              : 'Audio ${track.id}';
          _showHudToast(label, icon: Icons.audiotrack_rounded);
        }
      },
    );
  }

  void _openSubtitleTrackSheet() {
    _onUserInteraction();
    final combined = _buildCombinedSubtitleTracks();

    SubtitleTrackSheet.show(
      context: context,
      tracks: combined,
      currentTrack: _trackInfo.currentSubtitleTrack,
      onTrackSelected: (track) async {
        _userSelectedSubtitleThisSession = true;
        await _controller.setSubtitleTrack(track);
        unawaited(
          ref
              .read(subtitleSettingsProvider.notifier)
              .recordTrackSelection(track, filename: _resolveFilename()),
        );
        if (mounted) {
          final label = track.id == 'no' ? 'Subtitles Off' : track.title;
          _showHudToast(label, icon: Icons.subtitles_rounded);
        }
      },
    );
  }

  Future<void> _togglePlayPause() async {
    _onUserInteraction();
    if (_casting) {
      final cast = ref.read(castControllerProvider);
      final playing = cast.playbackState == 'playing';
      await ref
          .read(castControllerProvider.notifier)
          .sendControl(playing ? 'pause' : 'play');
      _showHudToast(
        playing ? 'Paused on ${_castName()}' : 'Playing on ${_castName()}',
        icon: Icons.cast_connected_rounded,
      );
      return;
    }
    if (_state == PlayerPlaybackState.playing) {
      await _controller.pause();
      _cancelAutoHideTimer();
      setState(() => _controlsVisible = true);
    } else {
      await _controller.play();
      _resetAutoHideTimer();
    }
  }

  void _stepDpadScrub(int seconds) {
    _dpadScrubCommitTimer?.cancel();
    if (!_isDpadScrubbing) {
      _isDpadScrubbing = true;
      _dpadScrubPosition = _position > Duration.zero
          ? _position
          : _transportPosition;
    }

    final curSec = _dpadScrubPosition!.inSeconds;
    final maxSec = _transportDuration.inSeconds;
    final targetSec = maxSec > 0
        ? (curSec + seconds).clamp(0, maxSec)
        : ((curSec + seconds) < 0 ? 0 : (curSec + seconds));
    final target = Duration(seconds: targetSec);

    setState(() {
      _dpadScrubPosition = target;
      _controlsVisible = true;
      _tvFocusZone = TvPlayerFocusZone.timeline;
    });
    _cancelAutoHideTimer();

    final frameIndex = _computeFrameIndex(target);
    if (frameIndex != null) {
      _seekPreviewController.requestFrame(frameIndex);
    }

    // Manual commit on Select invariant: holding or stepping seek adjusts the scrub target
    // with continuous live preview frames without auto-committing. The user must press Select
    // to start playing there. Inactivity timer provides a generous 30s fallback to cancel.
    _dpadScrubInactivityTimer?.cancel();
    _dpadScrubInactivityTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) _cancelDpadScrub();
    });
  }

  Future<void> _seekRelative(
    int seconds, {
    bool fromDoubleTap = false,
    bool direct = false,
  }) async {
    _onUserInteraction();
    _hudTimer?.cancel();
    _seekSettleTimer?.cancel();

    final isTv = ref.read(isTvModeProvider);

    // On 10-foot TV remotes, non-direct timeline seeks enter a decoupled scrubbing mode
    // with continuous seek preview frame display.
    if (isTv && !fromDoubleTap && !direct) {
      _stepDpadScrub(seconds);
      return;
    }

    if (fromDoubleTap) {
      _doubleTapSeekTimer?.cancel();
      setState(() {
        _isDoubleTapSeeking = true;
        _accumulatedSeekSeconds = 0;
        if (_overlayType == PlaybackOverlayType.seeking) {
          _overlayType = PlaybackOverlayType.none;
        }
      });
      _doubleTapSeekTimer = Timer(const Duration(milliseconds: 1000), () {
        if (mounted) setState(() => _isDoubleTapSeeking = false);
      });
    } else {
      if (_overlayType == PlaybackOverlayType.seeking) {
        if ((_accumulatedSeekSeconds >= 0 && seconds >= 0) ||
            (_accumulatedSeekSeconds <= 0 && seconds <= 0)) {
          _accumulatedSeekSeconds += seconds;
        } else {
          _accumulatedSeekSeconds = seconds;
        }
      } else {
        _accumulatedSeekSeconds = seconds;
      }
      setState(() {
        _overlayType = PlaybackOverlayType.seeking;
      });
    }

    final cur = _transportPosition.inSeconds;
    final maxSec = _transportDuration.inSeconds;
    final targetSec = maxSec > 0
        ? (cur + seconds).clamp(0, maxSec)
        : ((cur + seconds) < 0 ? 0 : (cur + seconds));
    final target = Duration(seconds: targetSec);

    if (_casting) {
      _sendCastSeek(target);
    } else {
      await _controller.seek(target);
      _progress?.onSeek(target);
      if (mounted) {
        setState(() => _position = target);
      }
      if (direct && _state != PlayerPlaybackState.playing) {
        await _controller.play();
      }
    }

    if (!fromDoubleTap) {
      _seekSettleTimer = Timer(const Duration(milliseconds: 1000), () {
        if (mounted) {
          setState(() {
            _accumulatedSeekSeconds = 0;
            if (_overlayType == PlaybackOverlayType.seeking) {
              _overlayType = PlaybackOverlayType.none;
            }
          });
        }
      });
    }
  }

  Future<void> _commitDpadScrub() async {
    _dpadScrubInactivityTimer?.cancel();
    _dpadScrubCommitTimer?.cancel();
    if (!_isDpadScrubbing || _dpadScrubPosition == null) return;
    final target = _dpadScrubPosition!;
    setState(() {
      _isDpadScrubbing = false;
      _dpadScrubPosition = null;
      _position = target;
    });

    if (_casting) {
      _sendCastSeek(target);
    } else {
      await _controller.seek(target);
      _progress?.onSeek(target);
      await _controller.play();
    }

    _resetAutoHideTimer();
  }

  void _cancelDpadScrub() {
    _dpadScrubInactivityTimer?.cancel();
    _dpadScrubCommitTimer?.cancel();
    if (!_isDpadScrubbing) return;
    setState(() {
      _isDpadScrubbing = false;
      _dpadScrubPosition = null;
    });
    _seekPreviewController.reset();
    _resetAutoHideTimer();
  }

  void _onVolumeChanged(double val) {
    _onUserInteraction();
    setState(() => _volume = val);
    if (val > 0) {
      _lastPreMuteVolume = val;
    }
    _controller.setVolume(val);
  }

  void _onVerticalDragBegin(bool fromLeftHalf) {
    _dragStartVolume = _systemVolume;
    _dragStartBrightness = _brightness;
    if (!fromLeftHalf) {
      _mediaVolume.getVolume().then((value) {
        if (value != null) {
          _dragStartVolume = value.toDouble();
          _systemVolume = value.toDouble();
        }
      });
    }
  }

  void _onVerticalDragDelta(double fraction, bool fromLeftHalf) {
    if (fromLeftHalf) {
      _setBrightness(_dragStartBrightness + fraction);
    } else {
      _setVolumeFromGesture(_dragStartVolume + fraction * 100.0);
    }
  }

  void _setBrightness(double value) {
    final next = value.clamp(0.01, 1.0);
    setState(() => _brightness = next);
    _brightnessService.setBrightness(next);
    _showHudToast(
      '${(next * 100).round()}% Brightness',
      icon: Icons.brightness_6_rounded,
    );
  }

  void _setVolumeFromGesture(double value) {
    final next = value.clamp(0.0, 100.0);
    final percent = next.round();
    _systemVolume = percent.toDouble();
    _mediaVolume.setVolume(percent);
    _showHudToast(
      '$percent% Volume',
      icon: percent <= 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
    );
  }

  void _toggleMute() {
    _onUserInteraction();
    if (_volume > 0) {
      _lastPreMuteVolume = _volume;
      _onVolumeChanged(0);
      _showHudToast('Muted', icon: Icons.volume_off_rounded);
    } else {
      final restore = _lastPreMuteVolume > 0 ? _lastPreMuteVolume : 100.0;
      _onVolumeChanged(restore);
      _showHudToast(
        '${restore.round()}% Volume',
        icon: Icons.volume_up_rounded,
      );
    }
  }

  Future<void> _toggleFullscreen() async {
    _onUserInteraction();
    setState(() {
      _isFullscreen = !_isFullscreen;
    });
    try {
      if (_isFullscreen) {
        await defaultEnterNativeFullscreen();
      } else {
        await defaultExitNativeFullscreen();
      }
    } catch (_) {}
    if (mounted) {
      _showHudToast(
        _isFullscreen ? 'Fullscreen' : 'Exited Fullscreen',
        icon: _isFullscreen
            ? Icons.fullscreen_rounded
            : Icons.fullscreen_exit_rounded,
      );
    }
  }

  void _onSeek(Duration target) {
    _onUserInteraction();
    if (_casting) {
      _sendCastSeek(target);
      return;
    }
    _controller.seek(target);
    _progress?.onSeek(target);
    setState(() => _position = target);
  }

  void _onScrubbingChanged(bool isScrubbing) {
    setState(() => _isScrubbing = isScrubbing);
    if (isScrubbing) {
      _cancelAutoHideTimer();
      _controlsVisible = true;
    } else {
      if (_state == PlayerPlaybackState.playing) {
        _resetAutoHideTimer();
      }
    }
  }

  void _triggerTvControlAction(int index) {
    switch (index) {
      case 0:
        _restart();
        break;
      case 1:
        _togglePlayPause();
        break;
      case 2:
        _toggleMute();
        break;
      case 3:
        _openPlaybackSpeedSheet();
        break;
      case 4:
        _openQualitySheet();
        break;
      case 5:
        _openSettingsSheet();
        break;
      case 6:
        _toggleFullscreen();
        break;
    }
  }

  /// Computes the preview frame index for [target] using loaded preview metadata.
  /// Falls back to mathematical duration interval if metadata is still resolving.
  int? _computeFrameIndex(Duration target) {
    final meta = _previewMeta;
    final durationSec = _transportDuration.inMilliseconds / 1000.0;
    if (durationSec <= 0) return null;

    final interval =
        (meta != null ? (meta['interval'] as num?)?.toDouble() : null) ??
        (durationSec < 1800 ? 5.0 : (durationSec < 7200 ? 10.0 : 15.0));
    final count =
        (meta != null ? (meta['count'] as num?)?.toInt() : null) ??
        ((durationSec - 0.001) ~/ interval + 1);

    if (interval <= 0 || count <= 0) return null;
    final seconds = target.inMilliseconds / 1000.0;
    return (seconds / interval).floor().clamp(0, count - 1);
  }

  /// Called by [PlayerKeyDispatcher] after every D-pad timeline seek.
  /// Requests a preview frame for the current (post-seek or scrub) position.
  void _onDpadSeekPreviewRequest(Duration _) {
    final target = (_isDpadScrubbing && _dpadScrubPosition != null)
        ? _dpadScrubPosition!
        : _transportPosition;
    final frameIndex = _computeFrameIndex(target);
    if (frameIndex != null) {
      _seekPreviewController.requestFrame(frameIndex);
    }
  }

  bool _onHardwareKeyEvent(KeyEvent event) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    return _handleKeyEvent(event);
  }

  bool _handleKeyEvent(KeyEvent event) {
    final isTv = ref.read(isTvModeProvider);
    final key = event.logicalKey;

    final isBackKey =
        key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack;
    if (isBackKey && event is KeyDownEvent) {
      _backHandledByKeyEvent = true;
      Timer.run(() => _backHandledByKeyEvent = false);
    }

    final isLeftKey =
        key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.keyJ;
    final isRightKey =
        key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.keyL;

    // -------------------------------------------------------------
    // TV D-PAD TIMELINE SEEK & SCRUB STATE MACHINE
    // -------------------------------------------------------------
    if (isTv && (isLeftKey || isRightKey)) {
      final dir = isLeftKey ? -1 : 1;

      // When controls are visible AND focused on Zone 2 (action buttons),
      // Left/Right moves focus between buttons, not timeline seek.
      final isNavigatingControlsRow =
          _controlsVisible &&
          !_isDpadScrubbing &&
          _tvFocusZone == TvPlayerFocusZone.controls;

      if (!isNavigatingControlsRow) {
        if (event is KeyDownEvent) {
          _onUserInteraction();
          if (_isDpadScrubbing) {
            // Already in scrub mode: tap nudges scrub position by 10s
            _stepDpadScrub(dir * 10);
            return true;
          } else {
            // Normal playback: start hold detection
            _dpadHoldTimer?.cancel();
            _dpadHoldCount = 0;
            _dpadHoldTriggered = false;
            _dpadHoldTimer = Timer(const Duration(milliseconds: 250), () {
              if (!mounted) return;
              _dpadHoldTriggered = true;
              _stepDpadScrub(dir * 10);
            });
            return true;
          }
        } else if (event is KeyRepeatEvent) {
          // Held press: repeat event fired by OS
          _dpadHoldTimer?.cancel();
          _dpadHoldTriggered = true;
          _dpadHoldCount++;
          final step = PlayerKeyDispatcher.holdStep(_dpadHoldCount);
          _stepDpadScrub(dir * step);
          return true;
        } else if (event is KeyUpEvent) {
          // Key released
          _dpadHoldTimer?.cancel();
          if (!_dpadHoldTriggered && !_isDpadScrubbing) {
            // DOTTED PRESS: Key released before hold threshold without repeat!
            // Directly seek and play through!
            _seekRelative(dir * 10, direct: true);
          }
          // Reset hold tracking
          _dpadHoldCount = 0;
          _dpadHoldTriggered = false;
          return true;
        }
        return true;
      }
    }

    // Guard: Consume KeyUp events for remote navigation keys to prevent bubbling to background layers
    if (event is KeyUpEvent) {
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack) {
        return true;
      }
      return false;
    }

    return PlayerKeyDispatcher.handleKeyEvent(
      event: event,
      context: context,
      isTv: isTv,
      controlsVisible: _controlsVisible,
      isFullscreen: _isFullscreen,
      state: _state,
      volume: _volume,
      tvFocusZone: _tvFocusZone,
      tvFocusedControlIndex: _tvFocusedControlIndex,
      tvControlCount: _tvControlCount,
      onTogglePlayPause: _togglePlayPause,
      onSeekRelative: (s, {direct = false}) => _seekRelative(s, direct: direct),
      onUserInteraction: _onUserInteraction,
      onSetTvFocusZone: (zone) => setState(() => _tvFocusZone = zone),
      onSetTvFocusedControlIndex: (idx) =>
          setState(() => _tvFocusedControlIndex = idx),
      onTriggerTvControlAction: _triggerTvControlAction,
      onOpenSubtitleTrackSheet: _openSubtitleTrackSheet,
      onOpenAudioTrackSheet: _openAudioTrackSheet,
      onToggleMute: _toggleMute,
      onRestart: _restart,
      onHandleBack: ({required bool forceExit}) =>
          _handleBack(forceExit: forceExit),
      onHideControls: () => setState(() => _controlsVisible = false),
      onVolumeChanged: _onVolumeChanged,
      onShowHudToast: (msg, {icon}) => _showHudToast(msg, icon: icon),
      onToggleFullscreen: _toggleFullscreen,
      dpadHoldCount: _dpadHoldCount,
      onRequestSeekPreview: _previewMeta != null
          ? _onDpadSeekPreviewRequest
          : null,
      isDpadScrubbing: _isDpadScrubbing,
      onCommitDpadScrub: _commitDpadScrub,
      onCancelDpadScrub: _cancelDpadScrub,
    );
  }

  Future<void> _handleBack({bool forceExit = false}) async {
    final isTv = ref.read(isTvModeProvider);
    if (!forceExit) {
      if (_isDpadScrubbing) {
        _cancelDpadScrub();
        return;
      }
      if (!_controlsVisible) {
        _onUserInteraction();
        if (isTv) {
          setState(() => _tvFocusZone = TvPlayerFocusZone.timeline);
        }
        return;
      }
      if (!isTv && _isFullscreen) {
        await _toggleFullscreen();
        return;
      }
    }

    _cancelAutoHideTimer();
    _dpadScrubInactivityTimer?.cancel();
    _dpadScrubCommitTimer?.cancel();
    _castPollTimer?.cancel();
    _hudTimer?.cancel();
    _seekSettleTimer?.cancel();
    _doubleTapSeekTimer?.cancel();

    _progress?.flush();
    _progress?.dispose();

    try {
      await _controller.stop();
    } catch (_) {}

    if (mounted) {
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      } else {
        try {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go('/library');
          }
        } catch (_) {}
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _controller.pause();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKeyEvent);
    WidgetsBinding.instance.removeObserver(this);
    for (final s in _subscriptions) {
      s.cancel();
    }
    _cancelAutoHideTimer();
    _dpadScrubInactivityTimer?.cancel();
    _dpadScrubCommitTimer?.cancel();
    _castPollTimer?.cancel();
    _hudTimer?.cancel();
    _seekSettleTimer?.cancel();
    _doubleTapSeekTimer?.cancel();
    _dpadHoldTimer?.cancel();
    _metaCancelToken?.cancel();
    _previewCancelToken?.cancel();
    _subtitlesCancelToken?.cancel();
    _seekPreviewController.dispose();
    _keyboardFocusNode.dispose();
    _progress?.dispose();
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  Widget _buildPlayerStack({
    required bool isOpening,
    required bool hasError,
    required bool hasSubtitles,
  }) {
    final castState = ref.watch(castControllerProvider);
    final isTv = ref.watch(isTvModeProvider);
    final subSettings = ref.watch(subtitleSettingsProvider);
    final overlayStatus = _currentOverlayStatus;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. Isolated video surface with DoubleTapSeekDetector
        Positioned.fill(
          child: DoubleTapSeekDetector(
            onDoubleTapRewind: () => _seekRelative(-10, fromDoubleTap: true),
            onDoubleTapForward: () => _seekRelative(10, fromDoubleTap: true),
            onTap: _onSurfaceTap,
            onVerticalDragBegin: _onVerticalDragBegin,
            onVerticalDragDelta: _onVerticalDragDelta,
            child: _videoController != null
                ? PlayerSurface(
                    controller: _videoController!,
                    fit: _videoFit,
                    subtitleSettings: subSettings,
                  )
                : Container(color: Colors.black),
          ),
        ),

        // 1b. Deterministic Flutter subtitle overlay (Phone + 10-foot TV)
        if (hasSubtitles && _subtitleLines.isNotEmpty)
          Positioned.fill(
            child: PlayerSubtitleOverlay(
              lines: _subtitleLines,
              settings: subSettings,
              controlsVisible: _controlsVisible,
              isTv: isTv,
            ),
          ),

        // 2. Loading / Buffering indicator (rendered exclusively when status is opening or buffering)
        if (overlayStatus.isOpening || overlayStatus.isBuffering)
          IgnorePointer(
            child: PlayerLoadingIndicator(
              title:
                  overlayStatus.message ??
                  (overlayStatus.isOpening
                      ? 'Loading Media'
                      : 'Buffering Stream'),
              message:
                  overlayStatus.subMessage ??
                  (overlayStatus.isOpening
                      ? 'Initializing player & stream...'
                      : 'Filling playback buffer...'),
            ),
          ),

        // 3. Error display
        if (hasError)
          PlayerErrorCard(
            errorMessage: _errorMessage ?? 'Unknown error occurred.',
            onRetry: _openMedia,
            onBack: _handleBack,
          ),

        // 4. Controls Overlay
        if (!hasError)
          PlayerControlsOverlay(
            title: widget.title,
            subtitle: widget.subtitle,
            isVisible: _controlsVisible,
            isPlaying: castState.isCasting
                ? castState.playbackState == 'playing'
                : _state == PlayerPlaybackState.playing,
            isBuffering: castState.isCasting
                ? castState.playbackState == 'buffering'
                : overlayStatus.isBuffering,
            position: _transportPosition,
            duration: _transportDuration,
            volume: _volume,
            isFullscreen: _isFullscreen,
            onTogglePlay: _togglePlayPause,
            onVolumeChanged: _onVolumeChanged,
            onToggleMute: _toggleMute,
            onToggleFullscreen: () => _toggleFullscreen(),
            onBack: _handleBack,
            onUserInteraction: _onUserInteraction,
            onSeek: _onSeek,
            onScrubbingChanged: _onScrubbingChanged,
            seekPreviewController: _seekPreviewController,
            previewMeta: _previewMeta,
            onRestart: _restart,
            onOpenSpeedSheet: _openPlaybackSpeedSheet,
            onOpenQualitySheet: _openQualitySheet,
            selectedQualityLabel: _selectedQualityBadge,
            onOpenSettingsSheet: _openSettingsSheet,
            onSurfaceTap: _onSurfaceTap,
            onDoubleTapRewind: () => _seekRelative(-10, fromDoubleTap: true),
            onDoubleTapForward: () => _seekRelative(10, fromDoubleTap: true),
            playbackRate: _rate,
            hasActiveSubtitles: hasSubtitles,
            isDoubleTapSeeking: _isDoubleTapSeeking,
            isOverlayActive: overlayStatus.isVisible,
            onOpenCastSheet: isTv || _resolveFilename() == null
                ? null
                : _openCastSheet,
            isCasting: castState.isCasting,
            isTv: isTv,
            dpadScrubPosition: _isDpadScrubbing ? _dpadScrubPosition : null,
            isTimelineFocused:
                isTv && _tvFocusZone == TvPlayerFocusZone.timeline,
            tvFocusedControlIndex:
                (isTv && _tvFocusZone == TvPlayerFocusZone.controls)
                ? _tvFocusedControlIndex
                : -1,
          ),

        // 5. Action-feedback HUD / Seek feedback (rendered exclusively when status is seeking or toast)
        Positioned.fill(
          child: Align(
            alignment: const Alignment(0.0, -0.35),
            child: PlayerHudToast(
              message: (overlayStatus.isSeeking || overlayStatus.isToast)
                  ? overlayStatus.message
                  : null,
              icon: (overlayStatus.isSeeking || overlayStatus.isToast)
                  ? overlayStatus.icon
                  : null,
              isVisible: overlayStatus.isSeeking || overlayStatus.isToast,
            ),
          ),
        ),

        // 6. Cast Bar overlay
        if (castState.isCasting)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 68),
                child: Center(child: PlayerCastBar(cast: castState)),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTv = ref.watch(isTvModeProvider);
    final castState = ref.watch(castControllerProvider);
    final showFullscreen = isTv || _isFullscreen;

    ref.listen<SubtitleSettings>(subtitleSettingsProvider, (prev, next) {
      if (prev == null || prev.delaySeconds != next.delaySeconds) {
        unawaited(_controller.setSubtitleDelay(next.delaySeconds));
      }
      if (prev == null || prev.verticalPosition != next.verticalPosition) {
        unawaited(
          _controller.setSubtitlePosition(next.verticalPosition.mpvSubPos),
        );
      }
    });

    final isActuallyPlaying = castState.isCasting
        ? castState.playbackState == 'playing'
        : (_state == PlayerPlaybackState.playing ||
              (!_isBuffering &&
                  _position > Duration.zero &&
                  _state != PlayerPlaybackState.paused &&
                  _state != PlayerPlaybackState.completed));

    final isOpening =
        _state == PlayerPlaybackState.opening ||
        (_state == PlayerPlaybackState.idle && _errorMessage == null);
    final hasError =
        !isActuallyPlaying &&
        (_state == PlayerPlaybackState.error || _errorMessage != null);

    final hasSubtitles =
        _trackInfo.currentSubtitleTrack.id != 'no' &&
        _trackInfo.currentSubtitleTrack.id.isNotEmpty;

    final playerStack = _buildPlayerStack(
      isOpening: isOpening,
      hasError: hasError,
      hasSubtitles: hasSubtitles,
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_backHandledByKeyEvent) {
          _backHandledByKeyEvent = false;
          return;
        }
        await _handleBack();
      },
      child: Scaffold(
        backgroundColor: showFullscreen ? Colors.black : AppColors.background,
        body: FocusScope(
          autofocus: true,
          child: Focus(
            focusNode: _keyboardFocusNode,
            autofocus: true,
            child: MouseRegion(
              onHover: (_) => _onUserInteraction(),
              child: showFullscreen
                  ? playerStack
                  : SafeArea(
                      bottom: false,
                      child: Column(
                        children: [
                          const PlayerBrandHeader(),
                          const SizedBox(height: 8),
                          AspectRatio(
                            aspectRatio: 16 / 10.5,
                            child: Container(
                              color: Colors.black,
                              child: playerStack,
                            ),
                          ),
                          Expanded(
                            child: PlayerDetailsPanel(
                              title: widget.title,
                              subtitle: widget.subtitle,
                              serverOrigin:
                                  _apiServerOrigin() ?? 'http://127.0.0.1:8000',
                              filename: _resolveFilename() ?? 'Media Stream',
                              playbackMode: _playbackMode,
                              selectedQualityLabel: _selectedQualityBadge,
                              movieMeta: _movieMeta,
                              position: _position,
                              duration: _duration,
                              backLabel: widget.backLabel,
                              onBack: _handleBack,
                              onServerUrlChanged: (newUrl) async {
                                await SettingsService().setServerBaseUrl(
                                  newUrl,
                                );
                                if (mounted) {
                                  _showHudToast(
                                    'Server Saved: $newUrl',
                                    icon: Icons.check_circle_rounded,
                                  );
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
