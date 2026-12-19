import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/player_controller_interface.dart';

/// Optional hook used to wait for an external/server-extracted subtitle URL
/// (e.g. HTTP 202/503 extraction in progress) before handing it to libmpv.
typedef SubtitleUrlReadyPoller =
    Future<bool> Function(String url, Map<String, String>? headers);

/// Concrete adapter wrapping [Player] and [VideoController] behind [PlayerControllerInterface].
class MediaKitPlayerAdapter implements PlayerControllerInterface {
  static const String prefDecoderModeKey = 'player_decoder_mode';
  static const int _maxSubtitlePollAttempts = 12;

  final Player player;
  final SubtitleUrlReadyPoller? subtitleReadyPoller;
  VideoController? _videoController;

  DecoderMode _decoderMode = DecoderMode.hardwareDirect;
  late final Future<void> _decoderModeLoaded;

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

  PlayerSubtitleTrack? _desiredSubtitleTrack;
  PlayerAudioTrack? _desiredAudioTrack;
  int _openGeneration = 0;
  int _subtitleApplySeq = 0;
  bool _disposed = false;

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
  File? _activeTempSubtitleFile;

  MediaKitPlayerAdapter({
    Player? player,
    VideoController? videoController,
    DecoderMode? initialDecoderMode,
    this.subtitleReadyPoller,
  }) : player = player ?? Player() {
    _videoController = videoController;
    if (initialDecoderMode != null) {
      _decoderMode = initialDecoderMode;
    }
    _decoderModeLoaded = _loadSavedDecoderMode();
    unawaited(_configureNativeSubtitleDefaults());
    _initStreams();
  }

  /// Picks the best non-forced subtitle track from [tracks], preferring
  /// default English -> any non-forced English -> any non-forced default.
  /// Returns `null` if no non-forced candidate qualifies.
  static PlayerSubtitleTrack? pickBestNonForcedTrack(
    List<PlayerSubtitleTrack> tracks,
  ) {
    final candidates = tracks
        .where((t) => t.id != 'no' && t.id != 'auto' && !t.isForcedTrack)
        .toList();
    if (candidates.isEmpty) return null;
    for (final t in candidates) {
      if (t.isDefault && t.isEnglish) return t;
    }
    for (final t in candidates) {
      if (t.isEnglish) return t;
    }
    for (final t in candidates) {
      if (t.isDefault) return t;
    }
    return null;
  }

  Future<void> _configureNativeSubtitleDefaults() async {
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        // Prevent libmpv from silently auto-selecting a forced container track.
        await (nativePlatform as dynamic).setProperty('sub-auto', 'no');
      }
    } catch (e) {
      debugPrint(
        '[MediaKitPlayerAdapter] Failed to configure native sub-auto: $e',
      );
    }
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
        // If actively playing or loaded, re-anchor cleanly (using full HLS seek when on .m3u8)
        if (player.state.playing || player.state.position > Duration.zero) {
          if (_currentUrl != null && _currentUrl!.contains('.m3u8')) {
            await seek(position);
          } else {
            await player.seek(player.state.position);
          }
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
          if (_currentUrl != null && _currentUrl!.contains('.m3u8')) {
            await seek(position);
          } else {
            await player.seek(player.state.position);
          }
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
    if (_disposed) return;
    final nativeSubs = player.state.tracks.subtitle;
    final activeSub = player.state.track.subtitle;

    final subTracks = <PlayerSubtitleTrack>[
      PlayerSubtitleTrack.no,
      PlayerSubtitleTrack.auto,
    ];

    for (final s in nativeSubs) {
      if (s.id == 'no' || s.id == 'auto') continue;
      final title = s.title ?? s.language ?? 'Track ${s.id}';
      subTracks.add(
        PlayerSubtitleTrack(
          id: s.id,
          title: title,
          language: s.language,
          isExternal: s.uri,
          isForced: PlayerSubtitleTrack.detectForced(title: title, id: s.id),
        ),
      );
    }

    PlayerSubtitleTrack currentSub = PlayerSubtitleTrack(
      id: activeSub.id,
      title: activeSub.title ?? activeSub.language ?? activeSub.id,
      language: activeSub.language,
      isExternal: activeSub.uri,
      isForced: PlayerSubtitleTrack.detectForced(
        title: activeSub.title,
        id: activeSub.id,
      ),
    );

    // Prevent stale asynchronous libmpv `track` events (e.g. reverting to
    // `auto` while an external VTT is polling or after an explicit `no`) from
    // overwriting the user's explicit selection.
    final desiredSub = _desiredSubtitleTrack;
    if (desiredSub != null) {
      if (desiredSub.id == 'no') {
        currentSub = PlayerSubtitleTrack.no;
      } else if (desiredSub.effectiveUri != null) {
        if (activeSub.uri ||
            activeSub.id == 'auto' ||
            activeSub.id == 'no' ||
            activeSub.id.isEmpty ||
            activeSub.id == desiredSub.effectiveUri) {
          currentSub = desiredSub;
        }
      } else if (desiredSub.id != 'auto' &&
          (activeSub.id == 'auto' || activeSub.id.isEmpty)) {
        currentSub = desiredSub;
      }
    }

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

    PlayerAudioTrack currentAudio = PlayerAudioTrack(
      id: activeAudio.id,
      title: activeAudio.title ?? activeAudio.language ?? activeAudio.id,
      language: activeAudio.language,
      channels: activeAudio.channels,
    );

    final desiredAudio = _desiredAudioTrack;
    if (desiredAudio != null &&
        desiredAudio.id != 'auto' &&
        (activeAudio.id == 'auto' || activeAudio.id.isEmpty)) {
      currentAudio = desiredAudio;
    }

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
    final openGen = ++_openGeneration;
    _updateState(PlayerPlaybackState.opening);

    // Ensure saved decoder mode is loaded before applying native properties.
    await _decoderModeLoaded;

    // Teardown previous playback pipeline to flush hardware decoders on format/codec change
    _firstFrameTimeout?.cancel();
    _frameWatchdogSub?.cancel();
    _firstFrameRendered = false;
    await _cleanupTempSubtitleFile();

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
    if (headers != null) {
      _currentHeaders = headers;
    }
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

    // Set mpv native start & sub-auto properties prior to open
    try {
      final nativePlatform = player.platform;
      if (nativePlatform != null) {
        await (nativePlatform as dynamic).setProperty('sub-auto', 'no');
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

    if (externalSubtitleUrl != null &&
        externalSubtitleUrl.isNotEmpty &&
        _desiredSubtitleTrack == null) {
      _desiredSubtitleTrack = PlayerSubtitleTrack(
        id: externalSubtitleUrl,
        title: 'External Subtitle',
        isExternal: true,
        uri: externalSubtitleUrl,
      );
    }

    // Re-apply user-selected subtitle/audio tracks across HLS seeks & quality switches.
    if (_desiredSubtitleTrack != null || _desiredAudioTrack != null) {
      unawaited(_restoreDesiredTracksAfterOpen(openGen));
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

  Future<void> _restoreDesiredTracksAfterOpen(int openGen) async {
    if (_disposed || openGen != _openGeneration) return;

    final desiredSub = _desiredSubtitleTrack;
    final desiredAudio = _desiredAudioTrack;
    final needsNativeTracks =
        (desiredAudio != null &&
            desiredAudio.id != 'auto' &&
            desiredAudio.id != 'no') ||
        (desiredSub != null &&
            desiredSub.id != 'no' &&
            desiredSub.effectiveUri == null);

    if (needsNativeTracks) {
      final alreadyHasNative =
          player.state.tracks.subtitle.any(
            (s) => s.id != 'no' && s.id != 'auto',
          ) ||
          player.state.tracks.audio.any((a) => a.id != 'no' && a.id != 'auto');
      if (!alreadyHasNative) {
        try {
          await player.stream.tracks
              .firstWhere(
                (t) =>
                    t.subtitle.any((s) => s.id != 'no' && s.id != 'auto') ||
                    t.audio.any((a) => a.id != 'no' && a.id != 'auto'),
              )
              .timeout(const Duration(seconds: 3));
        } catch (_) {
          // Timeout or stream closed — proceed with whatever tracks exist.
        }
      }
    }

    if (_disposed || openGen != _openGeneration) return;

    // Restore explicit audio track if set.
    final activeDesiredAudio = _desiredAudioTrack;
    if (activeDesiredAudio != null && activeDesiredAudio.id != 'auto') {
      await _applyAudioTrackInternal(activeDesiredAudio);
    }

    // Restore explicit subtitle track if set.
    final activeDesiredSub = _desiredSubtitleTrack;
    if (activeDesiredSub != null) {
      await _applySubtitleTrackInternal(
        activeDesiredSub,
        ++_subtitleApplySeq,
      );
    }
  }

  Future<void> _cleanupTempSubtitleFile() async {
    final prev = _activeTempSubtitleFile;
    _activeTempSubtitleFile = null;
    if (prev != null) {
      try {
        if (await prev.exists()) {
          await prev.delete();
        }
      } catch (_) {}
    }
  }

  /// Polls an HTTP(S) subtitle URL when the server returns `202 Accepted` or
  /// `503 Service Unavailable` (on-demand embedded subtitle extraction), and
  /// downloads the `200 OK` WebVTT payload to a local temp `.vtt` file so
  /// `libmpv` does not need to re-authenticate or follow redirects.
  Future<String?> _prepareExternalSubtitleUri(
    String url,
    Map<String, String>? headers,
    int applySeq,
  ) async {
    if (subtitleReadyPoller != null) {
      final ready = await subtitleReadyPoller!(url, headers);
      return ready ? url : null;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return url;
    }

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      for (int attempt = 0; attempt < _maxSubtitlePollAttempts; attempt++) {
        if (_disposed || applySeq != _subtitleApplySeq) return null;
        try {
          final request = await client.getUrl(uri);
          headers?.forEach((k, v) => request.headers.set(k, v));
          final response = await request.close();
          if (response.statusCode == 200) {
            final bytes = await response.fold<List<int>>(
              <int>[],
              (acc, chunk) => acc..addAll(chunk),
            );
            if (_disposed || applySeq != _subtitleApplySeq) return null;
            if (bytes.isEmpty) return null;
            await _cleanupTempSubtitleFile();
            final tempFile = File(
              '${Directory.systemTemp.path}${Platform.pathSeparator}'
              'ms_sub_${identityHashCode(this)}_$applySeq.vtt',
            );
            await tempFile.writeAsBytes(bytes, flush: true);
            _activeTempSubtitleFile = tempFile;
            return tempFile.uri.toString();
          }
          await response.drain<void>();
          if (response.statusCode == 202 || response.statusCode == 503) {
            final retryHeader = response.headers.value('retry-after');
            final parsedSec = int.tryParse(retryHeader ?? '');
            final waitMs = parsedSec != null
                ? (parsedSec.clamp(1, 4) * 1000)
                : 1500;
            await Future<void>.delayed(Duration(milliseconds: waitMs));
            continue;
          }
          // Non-retryable HTTP status (e.g. 404/401)
          return null;
        } catch (e) {
          debugPrint(
            '[MediaKitPlayerAdapter] Subtitle poll attempt ${attempt + 1} failed: $e',
          );
          if (attempt + 1 < _maxSubtitlePollAttempts) {
            await Future<void>.delayed(const Duration(milliseconds: 1000));
          }
        }
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> setSubtitleTrack(PlayerSubtitleTrack track) async {
    _desiredSubtitleTrack = track;
    final applySeq = ++_subtitleApplySeq;

    // Reflect the user's pick immediately in _trackInfo so UI never flickers.
    _trackInfo = _trackInfo.copyWith(currentSubtitleTrack: track);
    if (!_disposed) {
      _tracksController.add(_trackInfo);
    }

    await _applySubtitleTrackInternal(track, applySeq);
  }

  Future<void> _applySubtitleTrackInternal(
    PlayerSubtitleTrack track,
    int applySeq,
  ) async {
    if (_disposed || applySeq != _subtitleApplySeq) return;

    if (track.id == 'no') {
      await _cleanupTempSubtitleFile();
      await player.setSubtitleTrack(SubtitleTrack.no());
    } else if (track.id == 'auto') {
      final best = pickBestNonForcedTrack(_trackInfo.subtitleTracks);
      if (best != null && best.effectiveUri != null) {
        await _applySubtitleTrackInternal(best, applySeq);
        return;
      } else if (best != null) {
        final nativeBest = player.state.tracks.subtitle
            .where((s) => s.id == best.id)
            .firstOrNull;
        await player.setSubtitleTrack(nativeBest ?? SubtitleTrack.no());
      } else {
        await player.setSubtitleTrack(SubtitleTrack.no());
      }
    } else if (track.effectiveUri != null) {
      final url = track.effectiveUri!;
      final resolvedUri = await _prepareExternalSubtitleUri(
        url,
        _currentHeaders,
        applySeq,
      );
      if (_disposed || applySeq != _subtitleApplySeq) return;
      if (resolvedUri == null) {
        debugPrint(
          '[MediaKitPlayerAdapter] Subtitle URL did not become ready: $url',
        );
        return;
      }
      await player.setSubtitleTrack(
        SubtitleTrack.uri(
          resolvedUri,
          title: track.title,
          language: track.language,
        ),
      );
    } else {
      SubtitleTrack? matched = player.state.tracks.subtitle
          .where((s) => s.id == track.id)
          .firstOrNull;
      if (matched == null &&
          track.language != null &&
          track.language!.isNotEmpty) {
        final targetLang = track.language!.toLowerCase();
        matched = player.state.tracks.subtitle
            .where(
              (s) =>
                  s.id != 'no' &&
                  s.id != 'auto' &&
                  (s.language ?? '').toLowerCase() == targetLang &&
                  !PlayerSubtitleTrack.detectForced(title: s.title, id: s.id),
            )
            .firstOrNull;
      }
      await player.setSubtitleTrack(matched ?? SubtitleTrack.no());
    }

    if (_disposed || applySeq != _subtitleApplySeq) return;
    _updateTracks();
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
    _desiredAudioTrack = track;
    _trackInfo = _trackInfo.copyWith(currentAudioTrack: track);
    if (!_disposed) {
      _tracksController.add(_trackInfo);
    }
    await _applyAudioTrackInternal(track);
  }

  Future<void> _applyAudioTrackInternal(PlayerAudioTrack track) async {
    if (_disposed) return;
    if (track.id == 'no') {
      await player.setAudioTrack(AudioTrack.no());
    } else if (track.id == 'auto') {
      await player.setAudioTrack(AudioTrack.auto());
    } else {
      AudioTrack? nativeAudio = player.state.tracks.audio
          .where((a) => a.id == track.id)
          .firstOrNull;
      if (nativeAudio == null &&
          track.language != null &&
          track.language!.isNotEmpty) {
        final targetLang = track.language!.toLowerCase();
        nativeAudio = player.state.tracks.audio
            .where(
              (a) =>
                  a.id != 'no' &&
                  a.id != 'auto' &&
                  (a.language ?? '').toLowerCase() == targetLang,
            )
            .firstOrNull;
      }
      await player.setAudioTrack(nativeAudio ?? AudioTrack.auto());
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
    _disposed = true;
    _subtitleApplySeq++;
    _openGeneration++;
    _firstFrameTimeout?.cancel();
    _frameWatchdogSub?.cancel();
    unawaited(_cleanupTempSubtitleFile());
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
