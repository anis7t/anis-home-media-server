import 'dart:io' show Platform;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../../features/auth/data/auth_secure_storage.dart';
import '../device/domain/device_capabilities.dart';
import '../errors/app_exception.dart';
import '../storage/device_identity_service.dart';

String? _extractAndroidVersion({
  required String androidVersion,
  required String operatingSystemVersion,
}) {
  final cleanNative = androidVersion.trim();
  if (cleanNative.isNotEmpty) {
    final m = RegExp(r'^([0-9]+(?:\.[0-9]+)*)').firstMatch(cleanNative);
    if (m != null) return m.group(1);
  }
  // Fall back to Dart's Platform.operatingSystemVersion while avoiding Android
  // build tags such as "UKR1.240726.001" where digits follow a build prefix.
  final androidPrefix = RegExp(r'Android\s+([0-9]+(?:\.[0-9]+)*)')
      .firstMatch(operatingSystemVersion);
  if (androidPrefix != null) return androidPrefix.group(1);

  final barePrefix =
      RegExp(r'^([0-9]+(?:\.[0-9]+)*)\b').firstMatch(operatingSystemVersion.trim());
  return barePrefix?.group(1);
}

/// Builds the client's User-Agent string.
///
/// The server classifies devices from this string (`parse_user_agent`):
/// `Android <ver>` gives the OS, `AndroidTV` marks Smart TVs, and `Mobile` marks
/// phones (without either token the Connected Devices dashboard falls back to
/// "Android Tablet").
@visibleForTesting
String buildClientUserAgent({
  required bool isWeb,
  required String platformName,
  required String operatingSystemVersion,
  bool isTv = false,
  String androidVersion = '',
}) {
  if (!isWeb && platformName == 'Android') {
    final version = _extractAndroidVersion(
      androidVersion: androidVersion,
      operatingSystemVersion: operatingSystemVersion,
    );
    final formFactor = isTv ? 'AndroidTV' : 'Mobile';
    return version == null
        ? 'MediaServer-Flutter/1.0 (Android; $formFactor; Dart)'
        : 'MediaServer-Flutter/1.0 (Android $version; $formFactor; Dart)';
  }
  return 'MediaServer-Flutter/1.0 ($platformName; Dart)';
}

/// Builds Chromium-compatible Client Hint headers for Android requests so the
/// server resolves real hardware make/model and Android version on first contact.
@visibleForTesting
Map<String, String> buildAndroidClientHintHeaders(
  DeviceCapabilities? capabilities,
) {
  final isTv = capabilities?.isTv ?? false;
  final model = capabilities?.model.trim() ?? '';
  final androidVersion = capabilities?.androidVersion.trim() ?? '';
  return <String, String>{
    'Sec-CH-UA-Platform': '"Android"',
    'Sec-CH-UA-Mobile': isTv ? '?0' : '?1',
    if (model.isNotEmpty) 'Sec-CH-UA-Model': '"$model"',
    if (androidVersion.isNotEmpty)
      'Sec-CH-UA-Platform-Version': '"$androidVersion"',
  };
}

/// Interceptor that attaches the persistent device ID, client metadata,
/// session token cookie, and optional Admin PIN header to all requests.
class DeviceAuthInterceptor extends Interceptor {
  final DeviceIdentityService _deviceIdentityService;
  final AuthSecureStorage? secureStorage;
  final VoidCallback? onUnauthorized;
  final DeviceCapabilities Function()? capabilitiesReader;

  DeviceAuthInterceptor(
    this._deviceIdentityService, {
    this.secureStorage,
    this.onUnauthorized,
    this.capabilitiesReader,
  });

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      final deviceId = await _deviceIdentityService.getOrCreateDeviceId();
      options.headers['X-Device-Id'] = deviceId;

      final platformStr = kIsWeb
          ? 'Web'
          : Platform.isWindows
              ? 'Windows'
              : Platform.isAndroid
                  ? 'Android'
                  : Platform.isIOS
                      ? 'iOS'
                      : Platform.isMacOS
                          ? 'macOS'
                          : Platform.isLinux
                              ? 'Linux'
                              : 'Unknown';

      final capabilities = capabilitiesReader?.call();
      final isTv = capabilities?.isTv ?? false;
      final androidVersion = capabilities?.androidVersion ?? '';

      options.headers['User-Agent'] = buildClientUserAgent(
        isWeb: kIsWeb,
        platformName: platformStr,
        operatingSystemVersion: kIsWeb ? '' : Platform.operatingSystemVersion,
        isTv: isTv,
        androidVersion: androidVersion,
      );
      if (!kIsWeb && platformStr == 'Android') {
        options.headers.addAll(buildAndroidClientHintHeaders(capabilities));
      }
      options.headers['Accept'] = 'application/json';

      // Attach active session token cookie and admin PIN if present
      if (secureStorage != null) {
        final token = await secureStorage!.getSessionToken();
        if (token != null && token.isNotEmpty) {
          final existingCookie = options.headers['Cookie'] as String?;
          final sessionCookie = 'session_token=$token';
          options.headers['Cookie'] =
              existingCookie != null && existingCookie.isNotEmpty
                  ? '$existingCookie; $sessionCookie'
                  : sessionCookie;
        }
      }
    } catch (e) {
      debugPrint('[DeviceAuthInterceptor] Failed to attach device identity or auth: $e');
    }

    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    AppException exception;
    switch (err.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        exception = const NetworkException(
          'Connection timed out. Please check your network and server address.',
        );
        break;
      case DioExceptionType.connectionError:
        exception = NetworkException(
          'Unable to reach media server at ${err.requestOptions.baseUrl}. Is the server online?',
        );
        break;
      case DioExceptionType.badResponse:
        final status = err.response?.statusCode;
        final msg = err.response?.statusMessage ?? 'Server returned error';
        if (status == 401) {
          onUnauthorized?.call();
        }
        exception = ServerException(
          'Server error ($status): $msg',
          statusCode: status,
          details: err.response?.data,
        );
        break;
      default:
        exception = AppException(err.message ?? 'An unexpected error occurred');
    }

    handler.next(err.copyWith(error: exception));
  }
}
