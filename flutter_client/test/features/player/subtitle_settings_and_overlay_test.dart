import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_server_client/features/player/data/media_kit_player_adapter.dart';
import 'package:media_server_client/features/player/domain/player_models.dart';
import 'package:media_server_client/features/player/domain/subtitle_settings.dart';
import 'package:media_server_client/features/player/presentation/screens/player_screen.dart';
import 'package:media_server_client/features/player/presentation/widgets/player_subtitle_overlay.dart';
import 'package:media_server_client/features/player/presentation/widgets/track_selector_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/recording_player_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SubtitleSettings & Persistence', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test(
      'persists all subtitle settings and clamps delay to [-5s, +5s]',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final notifier = container.read(subtitleSettingsProvider.notifier);
        await notifier.setFontSize(SubtitleFontSize.large);
        await notifier.setVerticalPosition(SubtitleVerticalPosition.top);
        await notifier.setHorizontalAlign(SubtitleHorizontalAlign.right);
        await notifier.setTextColor(SubtitleTextColor.cyan);
        await notifier.setBackgroundOpacity(SubtitleBackgroundOpacity.medium);
        await notifier.adjustDelaySeconds(0.25);
        await notifier.adjustDelaySeconds(10.0); // clamped to +5.0

        final current = container.read(subtitleSettingsProvider);
        expect(current.fontSize, SubtitleFontSize.large);
        expect(current.verticalPosition, SubtitleVerticalPosition.top);
        expect(current.horizontalAlign, SubtitleHorizontalAlign.right);
        expect(current.textColor, SubtitleTextColor.cyan);
        expect(current.backgroundOpacity, SubtitleBackgroundOpacity.medium);
        expect(current.delaySeconds, 5.0);
        expect(current.formatDelayLabel(), '+5.00s (Delayed)');

        await notifier.adjustDelaySeconds(-12.0); // clamped to -5.0
        expect(container.read(subtitleSettingsProvider).delaySeconds, -5.0);
        expect(
          container.read(subtitleSettingsProvider).formatDelayLabel(),
          '-5.00s (Advanced)',
        );

        await notifier.setDelaySeconds(-0.35);

        // Fresh container loads persisted values from SharedPreferences
        final reloaded = ProviderContainer();
        addTearDown(reloaded.dispose);
        reloaded.read(subtitleSettingsProvider);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final loaded = reloaded.read(subtitleSettingsProvider);
        expect(loaded.fontSize, SubtitleFontSize.large);
        expect(loaded.verticalPosition, SubtitleVerticalPosition.top);
        expect(loaded.horizontalAlign, SubtitleHorizontalAlign.right);
        expect(loaded.textColor, SubtitleTextColor.cyan);
        expect(loaded.backgroundOpacity, SubtitleBackgroundOpacity.medium);
        expect(loaded.delaySeconds, closeTo(-0.35, 0.001));
      },
    );

    test(
      'persists subtitlesEnabled, preferredLanguage, and per-file track ID across reloads',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final notifier = container.read(subtitleSettingsProvider.notifier);
        await notifier.ensureLoaded();

        const englishTrack = PlayerSubtitleTrack(
          id: 'embed:2',
          title: 'English (Full)',
          language: 'en',
        );

        await notifier.recordTrackSelection(
          englishTrack,
          filename: 'Dune.Part.Two.mkv',
        );

        var state = container.read(subtitleSettingsProvider);
        expect(state.subtitlesEnabled, isTrue);
        expect(state.preferredLanguage, 'en');
        expect(state.savedTrackIdFor('Dune.Part.Two.mkv'), 'embed:2');

        // Turning subtitles off persists disabled state without wiping saved map.
        await notifier.recordTrackSelection(
          PlayerSubtitleTrack.no,
          filename: 'Dune.Part.Two.mkv',
        );
        state = container.read(subtitleSettingsProvider);
        expect(state.subtitlesEnabled, isFalse);

        // Fresh container rehydrates persisted values from SharedPreferences.
        final reloaded = ProviderContainer();
        addTearDown(reloaded.dispose);
        await reloaded.read(subtitleSettingsProvider.notifier).ensureLoaded();
        final hydrated = reloaded.read(subtitleSettingsProvider);
        expect(hydrated.subtitlesEnabled, isFalse);
        expect(hydrated.preferredLanguage, 'en');
        expect(hydrated.savedTrackIdFor('Dune.Part.Two.mkv'), 'embed:2');

        // Selecting Auto re-enables subtitles and clears the per-file override.
        await reloaded
            .read(subtitleSettingsProvider.notifier)
            .recordTrackSelection(
              PlayerSubtitleTrack.auto,
              filename: 'Dune.Part.Two.mkv',
            );
        final afterAuto = reloaded.read(subtitleSettingsProvider);
        expect(afterAuto.subtitlesEnabled, isTrue);
        expect(afterAuto.savedTrackIdFor('Dune.Part.Two.mkv'), isNull);
      },
    );

    test(
      'pickBestNonForcedTrack excludes forced/signs tracks and prefers non-forced English',
      () {
        const forcedDefaultEn = PlayerSubtitleTrack(
          id: '1',
          title: 'English (Forced)',
          language: 'en',
          isDefault: true,
          isForced: true,
        );
        const signsTrack = PlayerSubtitleTrack(
          id: '2',
          title: 'English Signs & Songs',
          language: 'en',
          isDefault: true,
        );
        const fullEnglish = PlayerSubtitleTrack(
          id: '3',
          title: 'English (SDH)',
          language: 'en',
        );
        const defaultFrench = PlayerSubtitleTrack(
          id: '4',
          title: 'French',
          language: 'fr',
          isDefault: true,
        );

        final picked = MediaKitPlayerAdapter.pickBestNonForcedTrack(const [
          PlayerSubtitleTrack.no,
          PlayerSubtitleTrack.auto,
          forcedDefaultEn,
          signsTrack,
          defaultFrench,
          fullEnglish,
        ]);
        expect(picked?.id, '3');

        final forcedOnly = MediaKitPlayerAdapter.pickBestNonForcedTrack(const [
          PlayerSubtitleTrack.no,
          PlayerSubtitleTrack.auto,
          forcedDefaultEn,
          signsTrack,
        ]);
        expect(forcedOnly, isNull);
      },
    );
  });

  group('PlayerSubtitleOverlay Geometry & Live Styling', () {
    testWidgets(
      'places all 5 vertical presets at distinct Y coordinates (top < middle < raised < bottom < lowered)',
      (tester) async {
        Future<double> measureCenterY(
          SubtitleVerticalPosition pos, {
          bool controlsVisible = false,
        }) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 800,
                    height: 450,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        PlayerSubtitleOverlay(
                          lines: const ['Hello from Arrakis'],
                          settings: SubtitleSettings(verticalPosition: pos),
                          controlsVisible: controlsVisible,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          return tester
              .getCenter(find.byKey(const Key('player_subtitle_text')))
              .dy;
        }

        final yTop = await measureCenterY(SubtitleVerticalPosition.top);
        final yMiddle = await measureCenterY(SubtitleVerticalPosition.middle);
        final yRaised = await measureCenterY(SubtitleVerticalPosition.raised);
        final yBottom = await measureCenterY(SubtitleVerticalPosition.bottom);
        final yLowered = await measureCenterY(SubtitleVerticalPosition.lowered);

        expect(yTop, lessThan(yMiddle));
        expect(yMiddle, lessThan(yRaised));
        expect(yRaised, lessThan(yBottom));
        expect(yBottom, lessThan(yLowered));

        // Controls visible elevates bottom-anchored presets upward
        final yLoweredWithControls = await measureCenterY(
          SubtitleVerticalPosition.lowered,
          controlsVisible: true,
        );
        expect(yLoweredWithControls, lessThan(yLowered));
      },
    );

    testWidgets(
      'places horizontal left < center < right and applies live font size and color',
      (tester) async {
        Future<double> measureCenterX(SubtitleHorizontalAlign align) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 800,
                  height: 450,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      PlayerSubtitleOverlay(
                        lines: const ['Short cue'],
                        settings: SubtitleSettings(
                          horizontalAlign: align,
                          fontSize: SubtitleFontSize.huge,
                          textColor: SubtitleTextColor.yellow,
                          backgroundOpacity: SubtitleBackgroundOpacity.solid,
                        ),
                        controlsVisible: false,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final textWidget = tester.widget<Text>(
            find.byKey(const Key('player_subtitle_text')),
          );
          expect(textWidget.style?.color, SubtitleTextColor.yellow.color);
          expect(
            textWidget.style?.fontSize,
            greaterThan(
              PlayerSubtitleOverlay.resolveFontSize(
                450,
                SubtitleFontSize.normal,
              ),
            ),
          );
          return tester
              .getCenter(find.byKey(const Key('player_subtitle_text')))
              .dx;
        }

        final xLeft = await measureCenterX(SubtitleHorizontalAlign.left);
        final xCenter = await measureCenterX(SubtitleHorizontalAlign.center);
        final xRight = await measureCenterX(SubtitleHorizontalAlign.right);

        expect(xLeft, lessThan(xCenter));
        expect(xCenter, lessThan(xRight));
      },
    );
  });

  group('PlayerScreen & SubtitleTrackSheet Live Propagation', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets(
      'PlayerScreen renders PlayerSubtitleOverlay and forwards delay/position updates to controller',
      (tester) async {
        final controller = RecordingPlayerController();
        addTearDown(controller.dispose);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: PlayerScreen(
                mediaUrl: 'http://127.0.0.1:8000/media/test.mp4',
                title: 'Subtitle Test Movie',
                deviceId: 'dev_test',
                customController: controller,
              ),
            ),
          ),
        );
        await tester.pump();

        // Activate a track and emit a live cue
        await controller.setSubtitleTrack(
          const PlayerSubtitleTrack(id: '1', title: 'English', language: 'en'),
        );
        controller.emitSubtitle(const ['Live cue line']);
        await tester.pump();

        expect(find.byKey(const Key('player_subtitle_text')), findsOneWidget);
        expect(find.text('Live cue line'), findsOneWidget);

        // Update delay & vertical position -> forwarded to controller
        await container
            .read(subtitleSettingsProvider.notifier)
            .setDelaySeconds(0.5);
        await container
            .read(subtitleSettingsProvider.notifier)
            .setVerticalPosition(SubtitleVerticalPosition.top);
        await tester.pump();

        expect(controller.lastSubtitleDelay, closeTo(0.5, 0.001));
        expect(
          controller.lastSubtitlePosition,
          SubtitleVerticalPosition.top.mpvSubPos,
        );
      },
    );

    testWidgets(
      'SubtitleTrackSheet renders Style, Position, and Sync tabs with zero overflow on 320dp width',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: SubtitleTrackSheet(
                  tracks: const [PlayerSubtitleTrack.no],
                  currentTrack: PlayerSubtitleTrack.no,
                  onTrackSelected: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final tab in ['Style', 'Position', 'Sync']) {
          await tester.tap(find.text(tab));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await tester.tap(find.text('-250ms'));
        await tester.pump();
        expect(find.text('-0.25s (Advanced)'), findsOneWidget);
      },
    );
  });
}
