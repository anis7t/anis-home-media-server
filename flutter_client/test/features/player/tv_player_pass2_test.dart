import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_server_client/core/device/domain/device_capabilities.dart';
import 'package:media_server_client/core/device/data/device_capability_service.dart';
import 'package:media_server_client/features/player/domain/player_controller_interface.dart';
import 'package:media_server_client/features/player/presentation/screens/player_screen.dart';
import 'package:media_server_client/features/player/presentation/widgets/player_controls_overlay.dart';

class _FakeTvPass2PlayerController implements PlayerControllerInterface {
  Duration _position = const Duration(minutes: 5);
  final Duration _duration = const Duration(minutes: 90);
  PlayerPlaybackState _state = PlayerPlaybackState.playing;
  final bool _isBuffering = false;
  final double _rate = 1.0;
  double _volume = 80.0;
  final PlayerTrackInfo _trackInfo = const PlayerTrackInfo();

  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration>.broadcast();
  final _stateController = StreamController<PlayerPlaybackState>.broadcast();
  final _bufferingController = StreamController<bool>.broadcast();
  final _tracksController = StreamController<PlayerTrackInfo>.broadcast();
  final _dimensionsController = StreamController<VideoDimensions>.broadcast();
  final _subtitleController = StreamController<List<String>>.broadcast();

  bool playCalled = false;
  bool pauseCalled = false;
  bool stopCalled = false;
  bool setVolumeCalled = false;
  Duration? lastSeekTarget;

  @override
  Duration get position => _position;
  @override
  Duration get duration => _duration;
  @override
  PlayerPlaybackState get state => _state;
  @override
  bool get isBuffering => _isBuffering;
  @override
  double get rate => _rate;
  @override
  double get volume => _volume;
  @override
  VideoDimensions get dimensions => const VideoDimensions(1920, 1080);
  @override
  PlayerTrackInfo get trackInfo => _trackInfo;

  DecoderMode _decoderMode = DecoderMode.hardwareDirect;
  @override
  DecoderMode get decoderMode => _decoderMode;

  @override
  Future<void> setDecoderMode(DecoderMode mode) async {
    _decoderMode = mode;
  }

  @override
  Stream<Duration> get positionStream => _positionController.stream;
  @override
  Stream<Duration> get durationStream => _durationController.stream;
  @override
  Stream<PlayerPlaybackState> get stateStream => _stateController.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingController.stream;
  @override
  Stream<PlayerTrackInfo> get tracksStream => _tracksController.stream;
  @override
  Stream<VideoDimensions> get dimensionsStream => _dimensionsController.stream;
  @override
  Stream<List<String>> get subtitleStream => _subtitleController.stream;
  @override
  List<String> get currentSubtitle => const [];

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration? startPosition,
    String? externalSubtitleUrl,
    bool play = true,
  }) async {}
  @override
  Future<void> play() async {
    playCalled = true;
    _state = PlayerPlaybackState.playing;
    _stateController.add(_state);
  }

  @override
  Future<void> pause() async {
    pauseCalled = true;
    _state = PlayerPlaybackState.paused;
    _stateController.add(_state);
  }

  @override
  Future<void> stop() async {
    stopCalled = true;
    _state = PlayerPlaybackState.idle;
    _stateController.add(_state);
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeekTarget = position;
    _position = position;
    _positionController.add(_position);
  }

  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double volume) async {
    setVolumeCalled = true;
    _volume = volume;
  }

  @override
  Future<void> setAudioTrack(PlayerAudioTrack track) async {}
  @override
  Future<void> setSubtitleTrack(PlayerSubtitleTrack track) async {}
  @override
  Future<void> setSubtitleDelay(double seconds) async {}
  @override
  Future<void> setSubtitlePosition(int percent) async {}
  @override
  Future<void> dispose() async {
    await _positionController.close();
    await _durationController.close();
    await _stateController.close();
    await _bufferingController.close();
    await _tracksController.close();
    await _dimensionsController.close();
    await _subtitleController.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeTvPass2PlayerController controller;

  setUp(() {
    controller = _FakeTvPass2PlayerController();
  });

  tearDown(() async {
    await controller.dispose();
  });

  const tvCapabilities = DeviceCapabilities(
    isTv: true,
    isAmazonFireTv: true,
    hasTouchscreen: false,
    hasLeanbackFeature: true,
    model: 'AFTMM',
    manufacturer: 'Amazon',
  );

  Widget createTvPlayerApp() {
    return ProviderScope(
      overrides: [deviceCapabilitiesProvider.overrideWithValue(tvCapabilities)],
      child: MaterialApp(
        home: PlayerScreen(
          mediaUrl: 'http://127.0.0.1:8000/media/test.mp4',
          title: 'Pass 2 TV Player Test',
          deviceId: 'dev_tv_test',
          customController: controller,
        ),
      ),
    );
  }

  group('TV Player Pass 2: 2-Zone Focus & Remote Invariants', () {
    testWidgets('D-pad Up and Down do NOT alter volume on TV', (tester) async {
      await tester.pumpWidget(createTvPlayerApp());
      await tester.pump(const Duration(milliseconds: 100));

      final initialVolume = controller.volume;

      // Send D-pad Up
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump(const Duration(milliseconds: 100));

      // Send D-pad Down
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 100));

      // Volume should remain untouched because Fire TV remote has dedicated volume hardware
      expect(controller.setVolumeCalled, isFalse);
      expect(controller.volume, initialVolume);
    });

    testWidgets(
      'Consolidated TV bottom bar shows Settings and rightmost Fullscreen across indices 0..6',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(createTvPlayerApp());
        await controller.play();
        await tester.pump(const Duration(milliseconds: 100));

        // Standalone bottom/header icons moved to Gear must be absent
        expect(find.byTooltip('Aspect Ratio'), findsNothing);
        expect(find.byTooltip('Audio Tracks'), findsNothing);
        expect(find.byTooltip('Subtitles (c)'), findsNothing);
        expect(find.byTooltip('Cast to device'), findsNothing);

        // Settings & Fullscreen must be present on TV, with Fullscreen rightmost
        final settingsFinder = find.byTooltip('Settings');
        final fsFinder = find.byTooltip('Fullscreen (f)');
        expect(settingsFinder, findsOneWidget);
        expect(fsFinder, findsOneWidget);
        expect(
          tester.getTopLeft(settingsFinder).dx,
          lessThan(tester.getTopLeft(fsFinder).dx),
        );

        // Enter Zone 2 (controls row, starts at index 1: Play/Pause)
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          tester
              .widget<PlayerControlsOverlay>(find.byType(PlayerControlsOverlay))
              .tvFocusedControlIndex,
          1,
        );

        // Navigate right through 2 (Mute), 3 (Speed), 4 (Quality), 5 (Settings), 6 (Fullscreen)
        for (final expectedIdx in [2, 3, 4, 5, 6]) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump(const Duration(milliseconds: 80));
          expect(
            tester
                .widget<PlayerControlsOverlay>(
                  find.byType(PlayerControlsOverlay),
                )
                .tvFocusedControlIndex,
            expectedIdx,
          );
        }

        // Pressing Right again at index 6 clamps at 6
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          tester
              .widget<PlayerControlsOverlay>(find.byType(PlayerControlsOverlay))
              .tvFocusedControlIndex,
          6,
        );

        // Select on index 6 toggles Fullscreen on TV cleanly
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byTooltip('Exit Fullscreen (f)'), findsOneWidget);

        // Navigate left to index 5 (Settings) and press Select -> opens PlayerSettingsSheet
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 80));
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.text('Player Settings'), findsOneWidget);
      },
    );

    testWidgets(
      'TV remote Back key reveals controls when hidden and exits when visible',
      (tester) async {
        await tester.pumpWidget(createTvPlayerApp());
        await controller.play();
        await tester.pump(const Duration(milliseconds: 100));

        // 1. Controls are visible initially, Zone is timeline (Zone 1)
        final overlay1 = tester.widget<PlayerControlsOverlay>(
          find.byType(PlayerControlsOverlay),
        );
        expect(overlay1.isVisible, isTrue);
        expect(overlay1.isTimelineFocused, isTrue);

        // 2. Press ArrowDown to enter controls row (Zone 2)
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 100));

        final overlay2 = tester.widget<PlayerControlsOverlay>(
          find.byType(PlayerControlsOverlay),
        );
        expect(overlay2.isTimelineFocused, isFalse);
        expect(overlay2.tvFocusedControlIndex, greaterThanOrEqualTo(0));

        // 3. Fast-forward past auto-hide so controls become hidden
        await tester.pump(const Duration(seconds: 5));
        final overlayHidden = tester.widget<PlayerControlsOverlay>(
          find.byType(PlayerControlsOverlay),
        );
        expect(overlayHidden.isVisible, isFalse);

        // 4. Press Back / Escape key when hidden: reveals controls, restores timeline focus, keeps playing
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 100));

        final overlayRevealed = tester.widget<PlayerControlsOverlay>(
          find.byType(PlayerControlsOverlay),
        );
        expect(overlayRevealed.isVisible, isTrue);
        expect(overlayRevealed.isTimelineFocused, isTrue);
        expect(controller.stopCalled, isFalse);

        // 5. Press Back / Escape key when visible: stops player & exits
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 100));

        expect(controller.stopCalled, isTrue);
      },
    );
  });
}
