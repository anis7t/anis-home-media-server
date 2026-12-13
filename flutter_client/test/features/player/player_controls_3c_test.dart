import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_server_client/features/player/presentation/widgets/player_controls_overlay.dart';
import 'package:media_server_client/features/player/presentation/widgets/player_hud_toast.dart';

void main() {
  group('PlayerControlsOverlay Phase 3C & Consolidated Controls Tests', () {
    testWidgets(
      'renders consolidated bottom bar with zero top-right icons and Fullscreen rightmost',
      (tester) async {
        bool restarted = false;
        bool speedOpened = false;
        bool qualityOpened = false;
        bool castOpened = false;
        bool settingsOpened = false;
        bool fullscreenToggled = false;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 480,
                child: PlayerControlsOverlay(
                  title: 'Test Movie',
                  isVisible: true,
                  isPlaying: true,
                  isBuffering: false,
                  position: const Duration(seconds: 45),
                  duration: const Duration(minutes: 90),
                  volume: 80,
                  isFullscreen: false,
                  playbackRate: 1.25,
                  selectedQualityLabel: 'FHD',
                  hasActiveSubtitles: true,
                  onTogglePlay: () {},
                  onVolumeChanged: (_) {},
                  onToggleMute: () {},
                  onToggleFullscreen: () => fullscreenToggled = true,
                  onBack: () {},
                  onUserInteraction: () {},
                  onSeek: (_) {},
                  onRestart: () => restarted = true,
                  onOpenSpeedSheet: () => speedOpened = true,
                  onOpenQualitySheet: () => qualityOpened = true,
                  onOpenCastSheet: () => castOpened = true,
                  onOpenSettingsSheet: () => settingsOpened = true,
                ),
              ),
            ),
          ),
        );

        // Standalone Audio / Subtitle / Aspect Ratio icons must NOT be on the bar or top header
        expect(find.byIcon(Icons.audiotrack_rounded), findsNothing);
        expect(find.byIcon(Icons.subtitles_rounded), findsNothing);
        expect(find.byIcon(Icons.aspect_ratio_rounded), findsNothing);

        // Zero top-right icons: Cast is in bottom bar (y > 400), Back is in top-left (y < 100)
        final backTop = tester.getTopLeft(find.byTooltip('Back')).dy;
        final castTop = tester.getTopLeft(find.byTooltip('Cast to device')).dy;
        final settingsTop = tester.getTopLeft(find.byTooltip('Settings')).dy;
        final fsTop = tester.getTopLeft(find.byTooltip('Fullscreen (f)')).dy;
        expect(backTop, lessThan(100));
        expect(castTop, greaterThan(400));
        expect(settingsTop, greaterThan(400));
        expect(fsTop, greaterThan(400));

        // Ordering: Speed -> Quality -> Cast -> Settings -> Fullscreen (strictly rightmost)
        final speedLeft = tester.getTopLeft(find.text('1.25×')).dx;
        final qualityLeft = tester.getTopLeft(find.text('FHD')).dx;
        final castLeft = tester.getTopLeft(find.byTooltip('Cast to device')).dx;
        final settingsLeft = tester.getTopLeft(find.byTooltip('Settings')).dx;
        final fsLeft = tester.getTopLeft(find.byTooltip('Fullscreen (f)')).dx;
        expect(speedLeft, lessThan(qualityLeft));
        expect(qualityLeft, lessThan(castLeft));
        expect(castLeft, lessThan(settingsLeft));
        expect(settingsLeft, lessThan(fsLeft));

        // Verify callbacks
        await tester.tap(find.byIcon(Icons.replay_rounded));
        expect(restarted, isTrue);

        await tester.tap(find.text('1.25×'));
        expect(speedOpened, isTrue);

        await tester.tap(find.text('FHD'));
        expect(qualityOpened, isTrue);

        await tester.tap(find.byTooltip('Cast to device'));
        expect(castOpened, isTrue);

        await tester.tap(find.byTooltip('Settings'));
        expect(settingsOpened, isTrue);

        await tester.tap(find.byTooltip('Fullscreen (f)'));
        expect(fullscreenToggled, isTrue);
      },
    );

    testWidgets(
      'responsive layout hides volume slider on compact widths (< 620)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400, // Compact mobile width
                height: 700,
                child: PlayerControlsOverlay(
                  title: 'Compact View',
                  isVisible: true,
                  isPlaying: true,
                  isBuffering: false,
                  position: Duration.zero,
                  duration: const Duration(minutes: 60),
                  volume: 50,
                  isFullscreen: false,
                  onTogglePlay: () {},
                  onVolumeChanged: (_) {},
                  onToggleMute: () {},
                  onToggleFullscreen: () {},
                  onBack: () {},
                  onUserInteraction: () {},
                  onSeek: (_) {},
                ),
              ),
            ),
          ),
        );

        expect(find.byType(Slider), findsNothing);
        expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
      },
    );

    for (final width in [320.0, 360.0, 393.0, 412.0]) {
      testWidgets(
        'zero horizontal overflow and Fullscreen rightmost >=40dp tap target at ${width.toInt()}dp width',
        (tester) async {
          tester.view.physicalSize = Size(width, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          bool fsTapped = false;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: PlayerControlsOverlay(
                  title: 'Narrow Phone Test Movie With Long Title',
                  subtitle: 'Direct MP4 • 2160p',
                  isVisible: true,
                  isPlaying: true,
                  isBuffering: false,
                  position: const Duration(minutes: 12),
                  duration: const Duration(minutes: 120),
                  volume: 75,
                  isFullscreen: false,
                  playbackRate: 1.25,
                  selectedQualityLabel: '4K UHD',
                  onTogglePlay: () {},
                  onVolumeChanged: (_) {},
                  onToggleMute: () {},
                  onToggleFullscreen: () => fsTapped = true,
                  onBack: () {},
                  onUserInteraction: () {},
                  onSeek: (_) {},
                  onRestart: () {},
                  onOpenSpeedSheet: () {},
                  onOpenQualitySheet: () {},
                  onOpenCastSheet: () {},
                  onOpenSettingsSheet: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Assert zero layout/overflow exceptions
          expect(tester.takeException(), isNull);

          // Replay hidden below 360dp, visible at >= 360dp
          if (width < 360) {
            expect(find.byTooltip('Replay (Home / 0)'), findsNothing);
          } else {
            expect(find.byTooltip('Replay (Home / 0)'), findsOneWidget);
          }

          final fsFinder = find.byTooltip('Fullscreen (f)');
          final settingsFinder = find.byTooltip('Settings');
          final castFinder = find.byTooltip('Cast to device');
          expect(fsFinder, findsOneWidget);
          expect(settingsFinder, findsOneWidget);
          expect(castFinder, findsOneWidget);

          final fsRect = tester.getRect(fsFinder);
          final settingsRect = tester.getRect(settingsFinder);
          final castRect = tester.getRect(castFinder);

          // Fullscreen stays inside viewport and >= 40x40dp tappable
          expect(fsRect.right, lessThanOrEqualTo(width));
          expect(fsRect.width, greaterThanOrEqualTo(40.0));
          expect(fsRect.height, greaterThanOrEqualTo(40.0));

          // Non-overlapping horizontal ordering: Cast < Settings < Fullscreen
          expect(castRect.right, lessThanOrEqualTo(settingsRect.left + 0.1));
          expect(settingsRect.right, lessThanOrEqualTo(fsRect.left + 0.1));

          await tester.tap(fsFinder);
          expect(fsTapped, isTrue);
        },
      );
    }
  });

  group('PlayerHudToast Tests', () {
    testWidgets('renders message and icon when visible', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PlayerHudToast(
              message: '1.5× Speed',
              icon: Icons.speed_rounded,
              isVisible: true,
            ),
          ),
        ),
      );

      expect(find.text('1.5× Speed'), findsOneWidget);
      expect(find.byIcon(Icons.speed_rounded), findsOneWidget);
    });

    testWidgets('hides when isVisible is false', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PlayerHudToast(message: 'Hidden Toast', isVisible: false),
          ),
        ),
      );

      final animatedOpacity = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity),
      );
      expect(animatedOpacity.opacity, equals(0.0));
    });
  });
}
