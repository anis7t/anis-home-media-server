import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

File _resolveRepoFile(String relativeToFlutterClient) {
  final direct = File(relativeToFlutterClient);
  if (direct.existsSync()) {
    return direct;
  }
  final fromRoot = File('flutter_client/$relativeToFlutterClient');
  if (fromRoot.existsSync()) {
    return fromRoot;
  }
  throw StateError('Unable to locate $relativeToFlutterClient');
}

void main() {
  group('Android security configuration invariants', () {
    test(
      'AndroidManifest.xml enforces networkSecurityConfig and App Links',
      () {
        final manifest = _resolveRepoFile(
          'android/app/src/main/AndroidManifest.xml',
        ).readAsStringSync();

        expect(
          manifest,
          isNot(contains('android:usesCleartextTraffic="true"')),
        );
        expect(
          manifest,
          contains(
            'android:networkSecurityConfig="@xml/network_security_config"',
          ),
        );
        expect(manifest, contains('android:scheme="ahms"'));
        expect(manifest, contains('android:autoVerify="true"'));
        expect(manifest, contains('android:host="media.anisparvez.in"'));
        expect(manifest, contains('android:path="/auth/app-callback"'));
      },
    );

    test(
      'network_security_config.xml blocks cleartext for production domain',
      () {
        final nsc = _resolveRepoFile(
          'android/app/src/main/res/xml/network_security_config.xml',
        ).readAsStringSync();

        expect(nsc, contains('cleartextTrafficPermitted="false"'));
        expect(nsc, contains('anisparvez.in'));
      },
    );

    test(
      'MainActivity.kt gates custom Intent extras behind BuildConfig.DEBUG',
      () {
        final mainActivity = _resolveRepoFile(
          'android/app/src/main/kotlin/in/anisparvez/media_server_client/MainActivity.kt',
        ).readAsStringSync();

        expect(mainActivity, contains('if (!BuildConfig.DEBUG)'));
        // Both getInitialRoute and getDartEntrypointArgs must guard Intent extras.
        expect(
          RegExp(r'if \(!BuildConfig\.DEBUG\)').allMatches(mainActivity).length,
          greaterThanOrEqualTo(2),
        );
      },
    );

    test('build.gradle.kts enables BuildConfig, R8 minification, and v2/v3 signing', () {
      final gradle = _resolveRepoFile('android/app/build.gradle.kts')
          .readAsStringSync();

      expect(gradle, contains('buildConfig = true'));
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('enableV2Signing = true'));
      expect(gradle, contains('enableV3Signing = true'));
      expect(
        _resolveRepoFile('android/app/proguard-rules.pro').existsSync(),
        isTrue,
      );
    });
  });
}
