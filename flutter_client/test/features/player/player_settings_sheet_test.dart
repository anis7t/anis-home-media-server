import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_server_client/features/player/domain/playback_mode.dart';
import 'package:media_server_client/features/player/domain/player_models.dart';
import 'package:media_server_client/features/player/domain/subtitle_settings.dart';
import 'package:media_server_client/features/player/presentation/widgets/player_settings_sheet.dart';

void main() {
  group('PlayerSettingsSheet Multi-Level Drill-Down Tests', () {
    const audioTracks = [
      PlayerAudioTrack(
        id: '1',
        title: 'English',
        language: 'eng',
        channels: '5.1(side)',
        codec: 'eac3',
      ),
      PlayerAudioTrack(
        id: '2',
        title: 'Japanese',
        language: 'jpn',
        channels: 'stereo',
        codec: 'aac',
      ),
    ];

    const subtitleTracks = [
      PlayerSubtitleTrack(
        id: '1',
        title: 'English [Embedded]',
        language: 'eng',
      ),
      PlayerSubtitleTrack(
        id: 'http://127.0.0.1:8000/subtitles/test.mp4/en.srt',
        title: 'English (Local)',
        language: 'en',
        isExternal: true,
      ),
    ];

    Widget buildSheet({
      BoxFit currentFit = BoxFit.contain,
      ValueChanged<BoxFit>? onFitSelected,
      ValueChanged<PlayerAudioTrack>? onAudioTrackSelected,
      ValueChanged<PlayerSubtitleTrack>? onSubtitleTrackSelected,
      ValueChanged<DecoderMode>? onDecoderModeSelected,
    }) {
      return ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PlayerSettingsSheet(
              currentFit: currentFit,
              onFitSelected: onFitSelected ?? (_) {},
              audioTracks: audioTracks,
              currentAudioTrack: audioTracks.first,
              onAudioTrackSelected: onAudioTrackSelected ?? (_) {},
              subtitleTracks: subtitleTracks,
              currentSubtitleTrack: subtitleTracks.first,
              onSubtitleTrackSelected: onSubtitleTrackSelected ?? (_) {},
              currentDecoderMode: DecoderMode.hardwareDirect,
              onDecoderModeSelected: onDecoderModeSelected ?? (_) {},
              title: 'Dune Part Two (2024)',
              filename: 'Dune.Part.Two.2024.2160p.mkv',
              playbackMode: PlaybackMode.hls,
              selectedQualityLabel: '4K UHD',
              videoDimensions: const VideoDimensions(3840, 2160),
              position: const Duration(minutes: 15),
              duration: const Duration(minutes: 166),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'renders root menu and drills down to Aspect Ratio with back navigation',
      (tester) async {
        BoxFit? pickedFit;
        await tester.pumpWidget(
          buildSheet(onFitSelected: (fit) => pickedFit = fit),
        );

        expect(find.text('Player Settings'), findsOneWidget);
        expect(find.text('Aspect Ratio'), findsOneWidget);
        expect(find.text('Audio Tracks'), findsOneWidget);
        expect(find.text('Subtitles'), findsOneWidget);
        expect(find.text('Decoder Mode'), findsOneWidget);
        expect(find.text('Media Info'), findsOneWidget);

        // Drill down to Aspect Ratio
        await tester.tap(find.text('Aspect Ratio'));
        await tester.pumpAndSettle();

        // Breadcrumb & options visible
        expect(find.text('Settings'), findsOneWidget);
        expect(find.text('Fit'), findsOneWidget);
        expect(find.text('Fill / Crop'), findsOneWidget);
        expect(find.text('Stretch'), findsOneWidget);

        // Select Fill / Crop
        await tester.tap(find.text('Fill / Crop'));
        await tester.pump();
        expect(pickedFit, BoxFit.cover);

        // Select Stretch
        await tester.tap(find.text('Stretch'));
        await tester.pump();
        expect(pickedFit, BoxFit.fill);

        // Navigate back via header back button
        await tester.tap(find.byTooltip('Back to Settings'));
        await tester.pumpAndSettle();
        expect(find.text('Player Settings'), findsOneWidget);
      },
    );

    testWidgets('Escape key returns from submenu to root', (tester) async {
      await tester.pumpWidget(buildSheet());

      await tester.tap(find.text('Decoder Mode'));
      await tester.pumpAndSettle();

      expect(find.text('HW-DIRECT'), findsOneWidget);
      expect(find.text('HW-COMPAT'), findsOneWidget);
      expect(find.text('SW-CPU'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('Player Settings'), findsOneWidget);
    });

    testWidgets(
      'Audio Tracks, Subtitles (Tracks/Size/Position), Decoder Mode, and Media Info drill-downs work',
      (tester) async {
        PlayerAudioTrack? pickedAudio;
        PlayerSubtitleTrack? pickedSub;
        DecoderMode? pickedDecoder;

        await tester.pumpWidget(
          buildSheet(
            onAudioTrackSelected: (t) => pickedAudio = t,
            onSubtitleTrackSelected: (t) => pickedSub = t,
            onDecoderModeSelected: (m) => pickedDecoder = m,
          ),
        );

        // 1. Audio Tracks
        await tester.tap(find.text('Audio Tracks'));
        await tester.pumpAndSettle();
        expect(find.text('5.1(side) • EAC3'), findsOneWidget);
        expect(find.text('stereo • AAC'), findsOneWidget);
        await tester.tap(find.text('Japanese'));
        await tester.pump();
        expect(pickedAudio?.id, '2');

        await tester.tap(find.byTooltip('Back to Settings'));
        await tester.pumpAndSettle();

        // 2. Subtitles (Tracks, Style, Position, Sync)
        await tester.tap(find.text('Subtitles'));
        await tester.pumpAndSettle();
        expect(find.text('Tracks'), findsOneWidget);
        expect(find.text('Style'), findsOneWidget);
        expect(find.text('Position'), findsOneWidget);
        expect(find.text('Sync'), findsOneWidget);
        expect(find.text('English (Local)'), findsOneWidget);
        expect(find.text('Local'), findsOneWidget);

        await tester.tap(find.text('English (Local)'));
        await tester.pump();
        expect(pickedSub?.isExternal, isTrue);

        await tester.tap(find.text('Style'));
        await tester.pump();
        expect(find.text(SubtitleFontSize.large.label), findsOneWidget);
        expect(find.text(SubtitleTextColor.yellow.label), findsOneWidget);
        expect(
          find.text(SubtitleBackgroundOpacity.medium.label),
          findsOneWidget,
        );

        await tester.tap(find.text('Position'));
        await tester.pump();
        expect(
          find.text(SubtitleVerticalPosition.raised.label),
          findsOneWidget,
        );
        expect(find.text(SubtitleHorizontalAlign.left.label), findsOneWidget);

        await tester.tap(find.text('Sync'));
        await tester.pump();
        expect(find.text('0.00s (In Sync)'), findsOneWidget);
        await tester.tap(find.text('+250ms'));
        await tester.pump();
        expect(find.text('+0.25s (Delayed)'), findsOneWidget);

        await tester.tap(find.byTooltip('Back to Settings'));
        await tester.pumpAndSettle();

        // 3. Decoder Mode
        await tester.tap(find.text('Decoder Mode'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('HW-COMPAT'));
        await tester.pump();
        expect(pickedDecoder, DecoderMode.hardwareCopy);

        await tester.tap(find.byTooltip('Back to Settings'));
        await tester.pumpAndSettle();

        // 4. Media Info
        await tester.tap(find.text('Media Info'));
        await tester.pumpAndSettle();
        expect(find.text('Dune Part Two (2024)'), findsOneWidget);
        expect(find.text('Dune.Part.Two.2024.2160p.mkv'), findsOneWidget);
        expect(find.text('3840×2160'), findsOneWidget);
        expect(find.text('4K UHD'), findsOneWidget);
        expect(find.text('15:00 / 2:46:00'), findsOneWidget);
      },
    );

    testWidgets('renders with zero overflow on narrow 320dp phone width', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(buildSheet());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Media Info'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'didUpdateWidget syncs subtitle and decoder selections when parent props update',
      (tester) async {
        var activeSub = PlayerSubtitleTrack.no;
        var activeDecoder = DecoderMode.hardwareDirect;
        late StateSetter outerSetState;

        const englishSub = PlayerSubtitleTrack(
          id: 'embed:2',
          title: 'English (Full)',
          language: 'en',
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setState) {
                    outerSetState = setState;
                    return PlayerSettingsSheet(
                      currentFit: BoxFit.contain,
                      onFitSelected: (_) {},
                      audioTracks: audioTracks,
                      currentAudioTrack: audioTracks.first,
                      onAudioTrackSelected: (_) {},
                      subtitleTracks: const [
                        PlayerSubtitleTrack.no,
                        englishSub,
                      ],
                      currentSubtitleTrack: activeSub,
                      onSubtitleTrackSelected: (_) {},
                      currentDecoderMode: activeDecoder,
                      onDecoderModeSelected: (_) {},
                      title: 'Dune Part Two (2024)',
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Off'), findsWidgets);

        outerSetState(() {
          activeSub = englishSub;
          activeDecoder = DecoderMode.software;
        });
        await tester.pumpAndSettle();

        expect(find.text('English (Full)'), findsOneWidget);
        expect(find.text(DecoderMode.software.settingsBadge), findsOneWidget);
      },
    );

    testWidgets(
      'D-pad drill-down transfers focus into Decoder Mode and back to root',
      (tester) async {
        await tester.pumpWidget(buildSheet());
        await tester.pumpAndSettle();

        // Root initially has focus on a TvFocusable item (Aspect Ratio)
        final initialFocus = FocusManager.instance.primaryFocus;
        expect(initialFocus, isNotNull);

        // Navigate down to Decoder Mode (3 steps down from Aspect Ratio)
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();

        expect(find.text('HW-DIRECT'), findsOneWidget);
        final decoderFocus = FocusManager.instance.primaryFocus;
        expect(decoderFocus, isNotNull);
        expect(decoderFocus?.debugLabel, 'settings_level_initial');

        // Go back to root via Back/Escape -> focus should return to Decoder Mode row
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(find.text('Player Settings'), findsOneWidget);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'root_decoderMode',
        );
      },
    );
  });
}
