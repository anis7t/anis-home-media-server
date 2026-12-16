import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/player_controller_interface.dart';

/// Concrete adapter wrapping [Player] and [VideoController] behind [PlayerControllerInterface].
class MediaKitPlayerAdapter implements PlayerControllerInterface {
  static const String prefDecoderModeKey = 'player_decoder_mode';

  final Player player;
  VideoController? _videoController;

  DecoderMode _decoderMode = DecoderMode.hardwareDirect;

  @override
  DecoderMode get decoderMode => _decoderMode;

  VideoController get videoController => _videoController ??= VideoController(
    player,
    configuration: VideoControllerConfiguration(
      enableHardwareAcceleration: _decoderMode != DecoderMode.software,
      hwdec: defaultTargetPlatform == TargetPlatform.android
          ? _decoderMode.toMpvHwdec()
          : 'auto',
    ),
  );

  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration>.broadcast();
  final _stateController = StreamController<PlayerPlaybackState>.broadcast();
  final _dimensionsController = StreamController<VideoDimensions>.broadcast();
  final _tracksController = StreamController<PlayerTrackInfo>.broadcast();
  final _subtitleController = StreamController<List<String>>.broadcast();

  final List<StreamSubscription> _subscriptions = [];

  PlayerPlaybackState _state = PlayerPlaybackState.idle;
  VideoDimensions _dimensions = VideoDimensions.zero;
  PlayerTrackInfo _trackInfo = const PlayerTrackInfo();
  List<String> _currentSubtitle = const [];
  double _subtitleDelaySeconds = 0.0;
  int _subtitlePositionPercent = 96;

  bool _hwdecFailed = false;
  bool _firstFrameRendered = false;
  bool _hasCompletedFirstFrameEver = false;
  Timer? _firstFrameTimeout;
  StreamSubscription<Duration>? _frameWatchdogSub;

  Duration _baseTimelineOffset = Duration.zero;
  Duration? _totalKnownDuration;
  String? _currentUrl;
  Map<String, String>? _currentHeaders;
  String? _currentExternalSubtitleUrl;

  MediaKitPlayerAdapter({
    Player? player,
    VideoController? videoController,
    DecoderMode? initialDecoderMode,
  }) : player = player ?? Player() {
    _videoController = videoController;
    if (initialDecoderMode != null) {
      _decoderMode = initialDecoderMode;
    }
    _loadSavedDecoderMode();
    _initStreams();
  }

  Future<void> _loadSavedDecoderMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefDecoderModeKey);
      if (saved != null) {
        final mode = DecoderMode.values.firstWhere(
          (m) => m.name == saved,
          orElse: () => DecoderMode.hardwareDirect,
        );
        _decoderMode = mode;
        final nativePlatform = player.platform;
        if (nativePlatform != null) {
          await (nativePlatform as dynamic).setProperty(
            'hwdec',
            mode.toMpvHwdec(),
          );
        }
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to load saved decoder mode: $e',
      );
    }
  }

  @override
  Future<void> setDecoderMode(DecoderMode mode) async {
    if (_decoderMode == mode) return;
    _decoderMode = mode;
    final hwdec = mode.toMpvHwdec();
    debugPrint(
      '[MediaKitPlayerAdapter] Switching decoder mode to $mode (hwdec: $hwdec)',
    );

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefDecoderModeKey, mode.name);
    } catch (e) {
      debugPrint('[MediaKitPlayerAdapter] Failed to persist decoder mode: $e');
    }

    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        await (nativePlatform as dynamic).setProperty('hwdec', hwdec);
        // If actively playing or loaded, seek to current position to reinitialize decoder buffers cleanly
        if (player.state.playing || player.state.position > Duration.zero) {
          await player.seek(player.state.position);
        }
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to set native hwdec property: $e',
      );
    }
  }

  /// Automatically fall back to software decoding (libavcodec) if hardware decoding locks or fails.
  Future<void> fallbackToSoftwareDecoder() async {
    if (_hwdecFailed || _decoderMode == DecoderMode.software) return;
    _hwdecFailed = true;
    _decoderMode = DecoderMode.software;
    debugPrint(
      '[MediaKitPlayerAdapter] Falling back to software decoding (hwdec: no)',
    );
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        await (nativePlatform as dynamic).setProperty('hwdec', 'no');
        // Trigger a seek to current position so mpv flushes decoder buffers cleanly
        if (player.state.playing || player.state.position > Duration.zero) {
          await player.seek(player.state.position);
        }
      }
    } catch (e) {
      debugPrint('[MediaKitPlayerAdapter] Failed to switch hwdec property: $e');
    }
  }

  void _initStreams() {
    _subscriptions.add(
      player.stream.playing.listen((isPlaying) {
        if (player.state.buffering) {
          // preserve buffering state
        } else if (isPlaying) {
          _updateState(PlayerPlaybackState.playing);
        } else {
          _updateState(PlayerPlaybackState.paused);
        }
      }),
    );

    _subscriptions.add(
      player.stream.buffering.listen((isBuffering) {
        if (isBuffering) {
          // buffering does not necessarily change playback state to idle
        } else if (player.state.playing) {
          _updateState(PlayerPlaybackState.playing);
        } else {
          _updateState(PlayerPlaybackState.paused);
        }
      }),
    );

    _subscriptions.add(
      player.stream.completed.listen((isCompleted) {
        if (isCompleted) {
          _updateState(PlayerPlaybackState.completed);
        }
      }),
    );

    _subscriptions.add(
      player.stream.error.listen((errorMsg) {
        debugPrint('[MediaKitPlayerAdapter] Engine Log/Warning: $errorMsg');
        // If the player is actively playing or advancing position, mpv stream.error
        // frequently emits non-fatal warnings (demuxer sync, PTS gaps, audio packet drops).
        // Suppress state transition to error so active playback is not interrupted!
        if (player.state.playing || player.state.position > Duration.zero) {
          debugPrint(
            '[MediaKitPlayerAdapter] Suppressing non-fatal engine message during active playback: $errorMsg',
          );
          return;
        }
        _updateState(PlayerPlaybackState.error);
      }),
    );

    _subscriptions.add(player.stream.width.listen((_) => _updateDimensions()));
    _subscriptions.add(player.stream.height.listen((_) => _updateDimensions()));

    _subscriptions.add(
      player.stream.position.listen((p) {
        _positionController.add(p + _baseTimelineOffset);
      }),
    );

    _subscriptions.add(
      player.stream.duration.listen((d) {
        if (d > Duration.zero) {
          if (_totalKnownDuration == null ||
              _baseTimelineOffset == Duration.zero) {
            _totalKnownDuration = d + _baseTimelineOffset;
          }
          _durationController.add(
            _totalKnownDuration ?? (d + _baseTimelineOffset),
          );
        } else {
          _durationController.add(d);
        }
      }),
    );

    _subscriptions.add(player.stream.tracks.listen((_) => _updateTracks()));
    _subscriptions.add(player.stream.track.listen((_) => _updateTracks()));
    _subscriptions.add(
      player.stream.subtitle.listen((lines) {
        _currentSubtitle = List<String>.unmodifiable(lines);
        _subtitleController.add(_currentSubtitle);
      }),
    );
  }

  void _updateState(PlayerPlaybackState newState) {
    if (_state != newState) {
      _state = newState;
      _stateController.add(_state);
    }
  }

  void _updateDimensions() {
    final w = player.state.width ?? 0;
    final h = player.state.height ?? 0;
    _dimensions = VideoDimensions(w, h);
    _dimensionsController.add(_dimensions);
  }

  void _updateTracks() {
    final nativeSubs = player.state.tracks.subtitle;
    final activeSub = player.state.track.subtitle;

    final subTracks = <PlayerSubtitleTrack>[
      PlayerSubtitleTrack.no,
      PlayerSubtitleTrack.auto,
    ];

    for (final s in nativeSubs) {
      if (s.id == 'no' || s.id == 'auto') continue;
      subTracks.add(
        PlayerSubtitleTrack(
          id: s.id,
          title: s.title ?? s.language ?? 'Track ${s.id}',
          language: s.language,
          isExternal: s.uri,
        ),
      );
    }

    final currentSub = PlayerSubtitleTrack(
      id: activeSub.id,
      title: activeSub.title ?? activeSub.language ?? activeSub.id,
      language: activeSub.language,
      isExternal: activeSub.uri,
    );

    final nativeAudios = player.state.tracks.audio;
    final activeAudio = player.state.track.audio;

    final audioTracks = <PlayerAudioTrack>[
      PlayerAudioTrack.auto,
      PlayerAudioTrack.no,
    ];

    for (final a in nativeAudios) {
      if (a.id == 'no' || a.id == 'auto') continue;
      audioTracks.add(
        PlayerAudioTrack(
          id: a.id,
          title: a.title ?? a.language ?? 'Audio ${a.id}',
          language: a.language,
          channels: a.channels,
        ),
      );
    }

    final currentAudio = PlayerAudioTrack(
      id: activeAudio.id,
      title: activeAudio.title ?? activeAudio.language ?? activeAudio.id,
      language: activeAudio.language,
      channels: activeAudio.channels,
    );

    _trackInfo = PlayerTrackInfo(
      subtitleTracks: subTracks,
      currentSubtitleTrack: currentSub,
      audioTracks: audioTracks,
      currentAudioTrack: currentAudio,
    );
    _tracksController.add(_trackInfo);
  }

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<PlayerPlaybackState> get stateStream => _stateController.stream;

  @override
  Stream<bool> get bufferingStream => player.stream.buffering;

  @override
  Stream<PlayerTrackInfo> get tracksStream => _tracksController.stream;

  @override
  Stream<VideoDimensions> get dimensionsStream => _dimensionsController.stream;

  @override
  Stream<List<String>> get subtitleStream => _subtitleController.stream;

  @override
  Duration get position => player.state.position + _baseTimelineOffset;

  @override
  Duration get duration =>
      _totalKnownDuration ??
      (player.state.duration > Duration.zero
          ? player.state.duration + _baseTimelineOffset
          : player.state.duration);

  @override
  PlayerPlaybackState get state => _state;

  @override
  bool get isBuffering => player.state.buffering;

  @override
  double get rate => player.state.rate;

  @override
  double get volume => player.state.volume;

  @override
  VideoDimensions get dimensions => _dimensions;

  @override
  PlayerTrackInfo get trackInfo => _trackInfo;

  @override
  List<String> get currentSubtitle => _currentSubtitle;

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration? startPosition,
    String? externalSubtitleUrl,
    bool play = true,
  }) async {
    _updateState(PlayerPlaybackState.opening);

    // Teardown previous playback pipeline to flush hardware decoders on format/codec change
    _firstFrameTimeout?.cancel();
    _frameWatchdogSub?.cancel();
    _firstFrameRendered = false;

    try {
      if (player.state.playing ||
          player.state.position > Duration.zero ||
          player.state.playlist.medias.isNotEmpty) {
        await player.stop();
      }
    } catch (e) {
      debugPrint('[MediaKitPlayerAdapter] Clean stop before open error: $e');
    }

    _currentUrl = url;
    _currentHeaders = headers;
    _currentExternalSubtitleUrl = externalSubtitleUrl;

    final isHls = url.contains('.m3u8');
    final hasStartPosition =
        startPosition != null && startPosition > Duration.zero;

    String effectiveUrl = url;
    if (isHls && hasStartPosition) {
      _baseTimelineOffset = startPosition;
      final uri = Uri.parse(url);
      final queryParams = Map<String, String>.from(uri.queryParameters);
      queryParams['start'] = (startPosition.inMilliseconds / 1000.0)
          .toStringAsFixed(3);
      effectiveUrl = uri.replace(queryParameters: queryParams).toString();
      _positionController.add(startPosition);
      if (_totalKnownDuration != null) {
        _durationController.add(_totalKnownDuration!);
      }
    } else {
      _baseTimelineOffset = Duration.zero;
      if (!hasStartPosition) {
        _totalKnownDuration = null;
      }
    }

    // Set mpv native start property prior to open so libmpv natively anchors the timeline
    // For sliced HLS streams, the playlist starts directly at the target segment, so libmpv start must be none
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        if (!isHls && hasStartPosition) {
          final sec = (startPosition.inMilliseconds / 1000.0).toStringAsFixed(
            3,
          );
          await (nativePlatform as dynamic).setProperty('start', sec);
        } else {
          await (nativePlatform as dynamic).setProperty('start', 'none');
        }
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to set native start property: $e',
      );
    }

    final media = Media(
      effectiveUrl,
      httpHeaders: headers,
      start: (!isHls && hasStartPosition) ? startPosition : null,
    );

    // Pass the intended play state directly to prevent libmpv pause/play deadlocks
    await player.open(media, play: play);

    // Once duration is resolved and stream is parsed, verify position is aligned for non-HLS streams
    if (!isHls && hasStartPosition) {
      unawaited(
        player.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .then((_) async {
              // If after load the position is far from startPosition (e.g. at 0), issue corrective seek
              if ((player.state.position - startPosition).abs() >
                  const Duration(seconds: 3)) {
                try {
                  await player.seek(startPosition);
                } catch (e) {
                  debugPrint(
                    '[MediaKitPlayerAdapter] Corrective post-load seek error: $e',
                  );
                }
              }
            })
            .catchError((_) {}),
      );
    }

    if (externalSubtitleUrl != null && externalSubtitleUrl.isNotEmpty) {
      try {
        await player.setSubtitleTrack(
          SubtitleTrack.uri(externalSubtitleUrl, title: 'External Subtitle'),
        );
      } catch (e) {
        debugPrint(
          '[MediaKitPlayerAdapter] Failed to set external subtitle: $e',
        );
      }
    }

    await _applyNativeSubtitleProperties();

    if (!_hwdecFailed && defaultTargetPlatform == TargetPlatform.android) {
      // If hardware decoder drops frames or fails to paint within 8s (and not actively buffering), fallback to CPU
      _firstFrameTimeout = Timer(const Duration(seconds: 8), () {
        if (!_firstFrameRendered && !player.state.buffering) {
          debugPrint(
            '[MediaKitPlayerAdapter] First frame not rendered after 8s; falling back to software decoding',
          );
          fallbackToSoftwareDecoder();
        }
      });

      // 1. Initial cold-start listener on controller texture
      if (!_hasCompletedFirstFrameEver) {
        try {
          videoController.waitUntilFirstFrameRendered
              .then((_) {
                _hasCompletedFirstFrameEver = true;
                _firstFrameRendered = true;
                _firstFrameTimeout?.cancel();
                _frameWatchdogSub?.cancel();
              })
              .catchError((_) {});
        } catch (_) {}
      }

      // 2. Watch position progression to confirm active rendering across quality changes.
      // Must not disarm immediately on stale pos > Duration.zero from the previous stream.
      // For sliced HLS streams, player.stream.position counts from 0s relative to the slice.
      final baselinePos = (!isHls && hasStartPosition)
          ? startPosition
          : Duration.zero;
      _frameWatchdogSub = player.stream.position.listen((pos) {
        if ((pos - baselinePos).abs() > const Duration(milliseconds: 200) &&
            pos > Duration.zero) {
          _firstFrameRendered = true;
          _firstFrameTimeout?.cancel();
          _frameWatchdogSub?.cancel();
        }
      });
    }

    if (play && !player.state.playing) {
      await player.play();
    }
  }

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> seek(Duration position) async {
    if (_currentUrl != null && _currentUrl!.contains('.m3u8')) {
      _positionController.add(position);
      if (_totalKnownDuration != null) {
        _durationController.add(_totalKnownDuration!);
      }
      await open(
        _currentUrl!,
        headers: _currentHeaders,
        startPosition: position,
        externalSubtitleUrl: _currentExternalSubtitleUrl,
        play: player.state.playing,
      );
    } else {
      await player.seek(position);
    }
  }

  @override
  Future<void> setRate(double rate) => player.setRate(rate);

  @override
  Future<void> setVolume(double volume) => player.setVolume(volume);

  @override
  Future<void> setSubtitleTrack(PlayerSubtitleTrack track) async {
    if (track.id == 'no') {
      await player.setSubtitleTrack(SubtitleTrack.no());
    } else if (track.id == 'auto') {
      await player.setSubtitleTrack(SubtitleTrack.auto());
    } else if (track.isExternal) {
      await player.setSubtitleTrack(
        SubtitleTrack.uri(track.id, title: track.title),
      );
    } else {
      final nativeSub = player.state.tracks.subtitle.firstWhere(
        (s) => s.id == track.id,
        orElse: () => SubtitleTrack.auto(),
      );
      await player.setSubtitleTrack(nativeSub);
    }
    _updateTracks();
    if (track.isExternal || track.id == 'no' || track.id == 'auto') {
      _trackInfo = _trackInfo.copyWith(currentSubtitleTrack: track);
      _tracksController.add(_trackInfo);
    }
    await _applyNativeSubtitleProperties();
  }

  Future<void> _applyNativeSubtitleProperties() async {
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        await (nativePlatform as dynamic).setProperty(
          'sub-delay',
          _subtitleDelaySeconds.toStringAsFixed(3),
        );
        await (nativePlatform as dynamic).setProperty(
          'sub-pos',
          _subtitlePositionPercent.toString(),
        );
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to apply native subtitle properties: $e',
      );
    }
  }

  @override
  Future<void> setSubtitleDelay(double seconds) async {
    final clamped = seconds.clamp(-5.0, 5.0);
    _subtitleDelaySeconds = clamped.abs() < 0.001 ? 0.0 : clamped;
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        await (nativePlatform as dynamic).setProperty(
          'sub-delay',
          _subtitleDelaySeconds.toStringAsFixed(3),
        );
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to set native sub-delay property: $e',
      );
    }
  }

  @override
  Future<void> setSubtitlePosition(int percent) async {
    _subtitlePositionPercent = percent.clamp(0, 100);
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        await (nativePlatform as dynamic).setProperty(
          'sub-pos',
          _subtitlePositionPercent.toString(),
        );
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to set native sub-pos property: $e',
      );
    }
  }

  @override
  Future<void> setAudioTrack(PlayerAudioTrack track) async {
    if (track.id == 'no') {
      await player.setAudioTrack(AudioTrack.no());
    } else if (track.id == 'auto') {
      await player.setAudioTrack(AudioTrack.auto());
    } else {
      final nativeAudio = player.state.tracks.audio.firstWhere(
        (a) => a.id == track.id,
        orElse: () => AudioTrack.auto(),
      );
      await player.setAudioTrack(nativeAudio);
    }
    _updateTracks();
  }

  @override
  Future<void> stop() async {
    await player.stop();
    _updateState(PlayerPlaybackState.idle);
  }

  @override
  Future<void> dispose() async {
    _firstFrameTimeout?.cancel();
    _frameWatchdogSub?.cancel();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _positionController.close();
    await _durationController.close();
    await _stateController.close();
    await _dimensionsController.close();
    await _tracksController.close();
    await _subtitleController.close();
    await player.dispose();
  }
}
