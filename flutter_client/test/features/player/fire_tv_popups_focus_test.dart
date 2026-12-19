import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_server_client/core/device/data/device_capability_service.dart';
import 'package:media_server_client/core/widgets/tv_focusable.dart';
import 'package:media_server_client/features/cast/presentation/widgets/cast_device_sheet.dart';
import 'package:media_server_client/features/library/data/repositories/library_repository.dart';
import 'package:media_server_client/features/library/domain/models/movie_item.dart';
import 'package:media_server_client/features/library/presentation/widgets/sort_filter_sheet.dart';
import 'package:media_server_client/features/library/presentation/widgets/transcode_gate_dialog.dart';

class _FakeLibraryRepository implements LibraryRepository {
  @override
  Future<bool> startTranscode(String filename) async => true;

  @override
  Future<Map<String, dynamic>> getTranscodeStatus(String filename) async => {
    'status': 'running',
    'percent': 42.5,
    'speed': 2.0,
    'encoded': 120.0,
    'duration': 300.0,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Fire TV Popup FocusScope & TvFocusable Tests', () {
    testWidgets(
      'TranscodeGateDialog wraps content in FocusScope and uses TvFocusable buttons',
      (tester) async {
        final movie = MovieItem(
          filename: 'sample.mkv',
          title: 'Sample Movie',
          duration: 300.0,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              isTvModeProvider.overrideWithValue(true),
              libraryRepositoryProvider.overrideWithValue(
                _FakeLibraryRepository(),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: TranscodeGateDialog(movie: movie, onPlayReady: () {}),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byType(FocusScope), findsWidgets);
        expect(find.byType(TvFocusable), findsNWidgets(2));
        expect(find.text('Wait in Background'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('transcode_gate_play_btn')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'SortFilterSheet uses FocusScope and TvFocusable sort options',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: Scaffold(body: SortFilterSheet())),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(FocusScope), findsWidgets);
        expect(find.byType(TvFocusable), findsWidgets);
        expect(find.text('Title (A → Z)'), findsOneWidget);
      },
    );

    testWidgets('CastDeviceSheet renders inside FocusScope without errors', (
      tester,
    ) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: CastDeviceSheet(filename: 'sample.mkv')),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(FocusScope), findsWidgets);
      expect(find.text('Cast to device'), findsOneWidget);
    });
  });
}
