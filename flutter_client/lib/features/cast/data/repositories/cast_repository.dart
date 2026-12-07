import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/api/api_client.dart';
import '../../../../core/errors/app_exception.dart';
import '../../../../core/storage/settings_service.dart';
import '../../domain/models/cast_device.dart';
import '../local/local_lan_cast_client.dart';

/// Casting repository supporting both:
/// - **Client-driven LAN casting** (when connected to a remote/AWS server):
///   the phone discovers DLNA/Chromecast receivers on its own Wi-Fi and points
///   them at signed/public stream URLs from `GET /api/cast/stream-urls/{file}`.
/// - **Server-driven LAN casting** (when connected to a local home server):
///   delegates discovery and transport control to `/api/cast/*`.
class CastRepository {
  final ApiClient _apiClient;
  final SettingsService? _settingsService;
  final LocalLanCastClient _localCast;
  final bool? _forceClientMode;

  CastRepository(
    this._apiClient, [
    this._settingsService,
    LocalLanCastClient? localCast,
    bool? forceClientMode,
  ]) : _localCast = localCast ?? LocalLanCastClient(),
       _forceClientMode = forceClientMode;

  Dio get _dio => _apiClient.dio;

  /// Returns `true` when [baseUrl] points to a non-LAN/remote host (e.g. AWS).
  static bool isRemoteServerUrl(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null || uri.host.isEmpty) return false;
    final host = uri.host.toLowerCase();
    if (host == 'localhost' || host == '::1' || host.startsWith('127.')) {
      return false;
    }
    final ip = InternetAddress.tryParse(host);
    if (ip != null && ip.type == InternetAddressType.IPv4) {
      final b = ip.rawAddress;
      if (b[0] == 10) return false;
      if (b[0] == 192 && b[1] == 168) return false;
      if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return false;
      if (b[0] == 169 && b[1] == 254) return false;
      if (b[0] == 127) return false;
    }
    if (ip != null && ip.type == InternetAddressType.IPv6) {
      final b = ip.rawAddress;
      if ((b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80)) {
        return false;
      }
    }
    return true;
  }

  bool get _useClientCast =>
      _forceClientMode ?? isRemoteServerUrl(_dio.options.baseUrl);

  Future<void> _ensureBaseUrl() async {
    if (_settingsService != null) {
      final savedUrl = await _settingsService.getServerBaseUrl();
      if (savedUrl.isNotEmpty && _dio.options.baseUrl != savedUrl) {
        _apiClient.updateBaseUrl(savedUrl);
      }
    }
  }

  /// Devices on the network. [refresh] asks for a new scan.
  Future<CastDiscovery> discover({bool refresh = false}) async {
    await _ensureBaseUrl();
    if (_useClientCast) {
      return _localCast.discover(refresh: refresh);
    }
    try {
      final response = await _dio.get(
        '/api/cast/devices',
        queryParameters: refresh ? {'refresh': '1'} : null,
      );
      if (response.statusCode == 200 && response.data is Map<String, dynamic>) {
        return CastDiscovery.fromJson(response.data as Map<String, dynamic>);
      }
      throw ServerException(
        'Unexpected response from /api/cast/devices',
        statusCode: response.statusCode,
      );
    } on DioException catch (e) {
      throw NetworkException(_messageFor(e, 'Could not list cast devices'));
    }
  }

  /// Fetch TV-reachable stream URLs from the server for client-driven casting.
  Future<CastStreamUrls> fetchStreamUrls(String filename) async {
    await _ensureBaseUrl();
    try {
      final encoded = filename.split('/').map(Uri.encodeComponent).join('/');
      final response = await _dio.get('/api/cast/stream-urls/$encoded');
      if (response.statusCode == 200 && response.data is Map<String, dynamic>) {
        final data = response.data as Map<String, dynamic>;
        if (data['ok'] == false) {
          throw ServerException(
            (data['error'] ?? 'Could not resolve stream URLs').toString(),
            statusCode: response.statusCode,
          );
        }
        return CastStreamUrls.fromJson(data);
      }
      throw ServerException(
        'Unexpected response from /api/cast/stream-urls',
        statusCode: response.statusCode,
      );
    } on DioException catch (e) {
      throw ServerException(
        _messageFor(e, 'Could not resolve stream URLs'),
        statusCode: e.response?.statusCode,
      );
    }
  }

  /// Asks a device to play [filename].
  Future<void> play({
    required String deviceId,
    required String filename,
    Duration? position,
    CastDevice? device,
  }) async {
    await _ensureBaseUrl();
    if (_useClientCast) {
      final target =
          device ??
          (await _localCast.discover()).devices
              .where((d) => d.id == deviceId)
              .firstOrNull;
      if (target == null) {
        throw ServerException('Selected cast device was not found on Wi-Fi');
      }
      final streams = await fetchStreamUrls(filename);
      await _localCast.play(
        device: target,
        streams: streams,
        position: position,
      );
      return;
    }
    try {
      final payload = <String, dynamic>{
        'device_id': deviceId,
        'filename': filename,
      };
      if (position != null) {
        payload['position'] = position.inMilliseconds / 1000.0;
      }
      final response = await _dio.post('/api/cast/play', data: payload);
      _requireOk(response);
    } on DioException catch (e) {
      throw ServerException(
        _messageFor(e, 'Could not start casting'),
        statusCode: e.response?.statusCode,
      );
    }
  }

  /// play / pause / stop / seek / volume.
  Future<void> control({
    required String deviceId,
    required String action,
    double? value,
  }) async {
    await _ensureBaseUrl();
    if (_useClientCast) {
      await _localCast.control(
        deviceId: deviceId,
        action: action,
        value: value,
      );
      return;
    }
    try {
      final payload = <String, dynamic>{
        'device_id': deviceId,
        'action': action,
      };
      if (value != null) payload['value'] = value;
      final response = await _dio.post('/api/cast/control', data: payload);
      _requireOk(response);
    } on DioException catch (e) {
      throw ServerException(
        _messageFor(e, 'Device did not accept $action'),
        statusCode: e.response?.statusCode,
      );
    }
  }

  Future<CastPlaybackStatus?> status(String deviceId) async {
    await _ensureBaseUrl();
    if (_useClientCast) {
      return _localCast.status(deviceId);
    }
    try {
      final response = await _dio.get(
        '/api/cast/status',
        queryParameters: {'device_id': deviceId},
      );
      final data = response.data;
      if (response.statusCode == 200 &&
          data is Map<String, dynamic> &&
          data['ok'] == true) {
        return CastPlaybackStatus.fromJson(data);
      }
      return null;
    } on DioException {
      return null;
    }
  }

  void _requireOk(Response response) {
    final data = response.data;
    if (response.statusCode == 200 && data is Map && data['ok'] == true) return;
    final message =
        (data is Map ? data['error']?.toString() : null) ??
        'Cast request failed';
    throw ServerException(message, statusCode: response.statusCode);
  }

  /// The server answers failures with `{"ok": false, "error": "..."}`; surface that
  /// text because it is the actionable part (e.g. "Chromecast cannot play .mkv ...").
  String _messageFor(DioException e, String fallback) {
    final data = e.response?.data;
    if (data is Map && data['error'] != null) return data['error'].toString();
    return e.message ?? fallback;
  }
}

final castRepositoryProvider = Provider<CastRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final settingsService = ref.watch(settingsServiceProvider);
  return CastRepository(apiClient, settingsService);
});
