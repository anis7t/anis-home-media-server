import 'dart:async';

import 'player_models.dart';

export 'player_models.dart';

/// Abstract contract decoupling presentation widgets from candidate player engines.
abstract class PlayerControllerInterface {
  /// Stream of current playback position.
  Stream<Duration> get positionStream;

  /// Stream of total media duration.
  Stream<Duration> get durationStream;

  /// Stream of player lifecycle states.
  Stream<PlayerPlaybackState> get stateStream;

  /// Stream of buffering status.
  Stream<bool> get bufferingStream;

  /// Stream of track changes (subtitles, audio).
  Stream<PlayerTrackInfo> get tracksStream;

  /// Stream of video dimensions.
  Stream<VideoDimensions> get dimensionsStream;

  /// Stream of active text subtitle cue lines.
  Stream<List<String>> get subtitleStream;

  /// Current position.
  Duration get position;

  /// Total duration.
  Duration get duration;

  /// Current playback state.
  PlayerPlaybackState get state;

  /// Whether player is currently buffering.
  bool get isBuffering;

  /// Current playback rate.
  double get rate;

  /// Current volume (0.0 to 100.0).
  double get volume;

  /// Current video dimensions.
  VideoDimensions get dimensions;

  /// Current track information.
  PlayerTrackInfo get trackInfo;

  /// Active text subtitle cue lines.
  List<String> get currentSubtitle;

  /// Current decoder acceleration mode.
  DecoderMode get decoderMode;

  /// Opens a media resource.
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration? startPosition,
    String? externalSubtitleUrl,
    bool play = true,
  });

  /// Starts or resumes playback.
  Future<void> play();

  /// Pauses playback.
  Future<void> pause();

  /// Seeks to [position].
  Future<void> seek(Duration position);

  /// Sets playback rate.
  Future<void> setRate(double rate);

  /// Sets volume (0.0 to 100.0).
  Future<void> setVolume(double volume);

  /// Sets subtitle track.
  Future<void> setSubtitleTrack(PlayerSubtitleTrack track);

  /// Shifts subtitle timing in seconds (positive delays, negative advances).
  Future<void> setSubtitleDelay(double seconds);

  /// Sets vertical subtitle position percentage (0 = top, 100 = bottom) for
  /// native/bitmap tracks rendered inside the video frame.
  Future<void> setSubtitlePosition(int percent);

  /// Sets audio track.
  Future<void> setAudioTrack(PlayerAudioTrack track);

  /// Sets decoder hardware acceleration mode.
  Future<void> setDecoderMode(DecoderMode mode);

  /// Stops playback.
  Future<void> stop();

  /// Disposes resources.
  Future<void> dispose();
}
