import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../domain/models/cast_device.dart';

/// Stream endpoints returned by `GET /api/cast/stream-urls/{filename}` for
/// client-driven casting from the phone to a local TV/Chromecast.
class CastStreamUrls {
  final String filename;
  final String title;
  final String directUrl;
  final String? hlsUrl;
  final bool hlsReady;
  final String contentType;
  final List<CastSubtitleUrl> subtitles;

  const CastStreamUrls({
    required this.filename,
    required this.title,
    required this.directUrl,
    this.hlsUrl,
    this.hlsReady = false,
    this.contentType = 'video/mp4',
    this.subtitles = const [],
  });

  factory CastStreamUrls.fromJson(Map<String, dynamic> json) {
    final subs = ((json['subtitles'] as List?) ?? const [])
        .whereType<Map>()
        .map((m) => CastSubtitleUrl.fromJson(m.cast<String, dynamic>()))
        .where((s) => s.url.isNotEmpty)
        .toList(growable: false);
    return CastStreamUrls(
      filename: (json['filename'] ?? '').toString(),
      title: (json['title'] ?? 'Media').toString(),
      directUrl: (json['direct_url'] ?? '').toString(),
      hlsUrl: json['hls_url']?.toString(),
      hlsReady: json['hls_ready'] == true,
      contentType: (json['content_type'] ?? 'video/mp4').toString(),
      subtitles: subs,
    );
  }
}

class CastSubtitleUrl {
  final String label;
  final String lang;
  final String url;

  const CastSubtitleUrl({
    required this.label,
    required this.lang,
    required this.url,
  });

  factory CastSubtitleUrl.fromJson(Map<String, dynamic> json) =>
      CastSubtitleUrl(
        label: (json['label'] ?? 'Subtitle').toString(),
        lang: (json['lang'] ?? 'en').toString(),
        url: (json['url'] ?? '').toString(),
      );
}

class LocalDlnaEndpoint {
  final CastDevice device;
  final String controlUrl;
  final String? renderingControlUrl;

  const LocalDlnaEndpoint({
    required this.device,
    required this.controlUrl,
    this.renderingControlUrl,
  });
}

class _CastTransportSession {
  final Socket socket;
  String transportId;
  int mediaSessionId = 0;
  int requestId = 1;
  final List<int> _buffer = [];
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  Map<String, dynamic>? lastMediaStatus;

  _CastTransportSession(this.socket, this.transportId) {
    socket.listen(_onData, onError: (_) => _failAll(), onDone: _failAll);
  }

  void _failAll() {
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(const SocketException('Cast connection closed'));
      }
    }
    _pending.clear();
  }

  void _onData(Uint8List chunk) {
    _buffer.addAll(chunk);
    while (_buffer.length >= 4) {
      final len =
          (_buffer[0] << 24) |
          (_buffer[1] << 16) |
          (_buffer[2] << 8) |
          _buffer[3];
      if (_buffer.length < 4 + len) break;
      final frame = Uint8List.fromList(_buffer.sublist(4, 4 + len));
      _buffer.removeRange(0, 4 + len);
      final msg = CastV2Codec.decode(frame);
      if (msg == null) continue;
      if (msg.namespace == 'urn:x-cast:com.google.cast.tp.heartbeat' &&
          msg.payload['type'] == 'PING') {
        send(
          'urn:x-cast:com.google.cast.tp.heartbeat',
          '{"type":"PONG"}',
          destinationId: 'receiver-0',
        );
        continue;
      }
      if (msg.namespace == 'urn:x-cast:com.google.cast.media' &&
          msg.payload['type'] == 'MEDIA_STATUS') {
        final statuses = msg.payload['status'];
        if (statuses is List && statuses.isNotEmpty && statuses.first is Map) {
          lastMediaStatus = Map<String, dynamic>.from(statuses.first as Map);
          final sid = lastMediaStatus?['mediaSessionId'];
          if (sid is int) mediaSessionId = sid;
        }
      }
      final rid = msg.payload['requestId'];
      if (rid is int && _pending.containsKey(rid)) {
        _pending.remove(rid)!.complete(msg.payload);
      }
    }
  }

  void send(
    String namespace,
    String payloadUtf8, {
    String destinationId = 'receiver-0',
  }) {
    final frame = CastV2Codec.encode(
      sourceId: 'sender-0',
      destinationId: destinationId,
      namespace: namespace,
      payloadUtf8: payloadUtf8,
    );
    socket.add(frame);
  }

  Future<Map<String, dynamic>> request(
    String namespace,
    Map<String, dynamic> body, {
    String destinationId = 'receiver-0',
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final rid = requestId++;
    final payload = Map<String, dynamic>.from(body)..['requestId'] = rid;
    final completer = Completer<Map<String, dynamic>>();
    _pending[rid] = completer;
    send(namespace, jsonEncode(payload), destinationId: destinationId);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(rid);
        throw TimeoutException('Cast receiver timed out');
      },
    );
  }

  Future<void> close() async {
    _failAll();
    await socket.close();
  }
}

/// Pure-Dart client-driven casting engine for phones on the same Wi-Fi as a
/// DLNA TV or Chromecast/Google TV, streaming from any reachable (e.g. AWS) URL.
class LocalLanCastClient {
  static const String ssdpMulticastIp = '239.255.255.250';
  static const int ssdpPort = 1900;
  static const String dlnaContentFeatures =
      'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';
  static const String defaultMediaReceiverAppId = 'CC1AD845';

  final Dio _http;
  final Map<String, LocalDlnaEndpoint> _dlnaCache = {};
  final Map<String, CastDevice> _castCache = {};
  final Map<String, _CastTransportSession> _castSessions = {};
  String? _activeFilename;

  LocalLanCastClient({Dio? http})
    : _http =
          http ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 4),
            ),
          );

  /// Discover DLNA MediaRenderers and Google Cast receivers on the phone's LAN.
  Future<CastDiscovery> discover({bool refresh = false}) async {
    if (!refresh && (_dlnaCache.isNotEmpty || _castCache.isNotEmpty)) {
      return CastDiscovery(
        devices: [
          ..._dlnaCache.values.map((e) => e.device),
          ..._castCache.values,
        ],
        scanning: false,
      );
    }

    final errors = <String, String>{};
    final locations = await _ssdpSearch().catchError((Object e) {
      errors['dlna'] = e.toString();
      return <String>{};
    });

    final discoveredHosts = <String>{};
    final nextDlna = <String, LocalDlnaEndpoint>{};
    for (final loc in locations) {
      final uri = Uri.tryParse(loc);
      if (uri != null && uri.host.isNotEmpty) {
        discoveredHosts.add(uri.host);
      }
      final ep = await _fetchDlnaDescription(loc);
      if (ep != null) {
        nextDlna[ep.device.id] = ep;
      }
    }

    // Also probe local Wi-Fi /24 gateway neighbours if SSDP returned few hosts.
    final localIps = await _localIpv4Addresses();
    for (final host in {
      ...discoveredHosts,
      ..._castCache.values.map((d) => d.host),
    }) {
      if (host.isEmpty) continue;
      final castDev = await probeEurekaHost(host);
      if (castDev != null) {
        _castCache[castDev.id] = castDev;
      }
    }

    if (_castCache.isEmpty && localIps.isNotEmpty) {
      // Probe common active hosts on the first private /24 subnet concurrently.
      final firstIp = localIps.first;
      final parts = firstIp.split('.');
      if (parts.length == 4) {
        final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
        final candidates = <String>[
          for (var i = 2; i <= 254; i++)
            if ('$prefix.$i' != firstIp) '$prefix.$i',
        ];
        await _probeHostsBounded(candidates);
      }
    }

    _dlnaCache
      ..clear()
      ..addAll(nextDlna);

    final devices = <CastDevice>[
      ..._dlnaCache.values.map((e) => e.device),
      ..._castCache.values,
    ];
    return CastDiscovery(devices: devices, scanning: false, errors: errors);
  }

  Future<void> _probeHostsBounded(List<String> hosts) async {
    const batchSize = 24;
    for (var i = 0; i < hosts.length; i += batchSize) {
      final slice = hosts.skip(i).take(batchSize);
      await Future.wait(
        slice.map((h) async {
          final dev = await probeEurekaHost(h);
          if (dev != null) {
            _castCache[dev.id] = dev;
          }
        }),
      );
    }
  }

  Future<Set<String>> _ssdpSearch() async {
    final locations = <String>{};
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    const req =
        'M-SEARCH * HTTP/1.1\r\n'
        'HOST: 239.255.255.250:1900\r\n'
        'MAN: "ssdp:discover"\r\n'
        'MX: 2\r\n'
        'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';
    final bytes = utf8.encode(req);
    socket.send(bytes, InternetAddress(ssdpMulticastIp), ssdpPort);

    final sub = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final dg = socket.receive();
      if (dg == null) return;
      final text = utf8.decode(dg.data, allowMalformed: true);
      final loc = extractSsdpLocation(text);
      if (loc != null && loc.isNotEmpty) {
        locations.add(loc);
      }
    });

    await Future<void>.delayed(const Duration(milliseconds: 2200));
    await sub.cancel();
    socket.close();
    return locations;
  }

  Future<List<String>> _localIpv4Addresses() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      return [
        for (final iface in ifaces)
          for (final addr in iface.addresses)
            if (!addr.isLoopback) addr.address,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<LocalDlnaEndpoint?> _fetchDlnaDescription(String location) async {
    try {
      final resp = await _http.get<String>(
        location,
        options: Options(responseType: ResponseType.plain),
      );
      if (resp.statusCode != 200 || resp.data == null) return null;
      return parseDlnaDeviceXml(location, resp.data!);
    } catch (_) {
      return null;
    }
  }

  Future<CastDevice?> probeEurekaHost(String host) async {
    try {
      final resp = await _http.get<dynamic>(
        'http://$host:8008/setup/eureka_info',
        queryParameters: {'params': 'version,device_info,name,build_info'},
        options: Options(
          sendTimeout: const Duration(milliseconds: 600),
          receiveTimeout: const Duration(milliseconds: 600),
        ),
      );
      if (resp.statusCode != 200 || resp.data is! Map) return null;
      final data = Map<String, dynamic>.from(resp.data as Map);
      final udn = (data['ssdp_udn'] ?? data['device_info']?['ssdp_udn'] ?? host)
          .toString();
      final name = (data['name'] ?? 'Chromecast').toString();
      final model = (data['device_info']?['model_name'] ?? 'Chromecast')
          .toString();
      return CastDevice(
        id: 'cast:$udn',
        name: name,
        kind: 'cast',
        model: model,
        host: host,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> play({
    required CastDevice device,
    required CastStreamUrls streams,
    Duration? position,
  }) async {
    _activeFilename = streams.filename;
    if (device.isChromecast) {
      await _castPlay(device: device, streams: streams, position: position);
      return;
    }
    final ep = _dlnaCache[device.id];
    if (ep == null) {
      throw Exception(
        'DLNA device ${device.name} is not in local discovery cache',
      );
    }
    final targetUrl = streams.directUrl.isNotEmpty
        ? streams.directUrl
        : (streams.hlsUrl ?? '');
    if (targetUrl.isEmpty) {
      throw Exception(
        'No playable stream URL available for ${streams.filename}',
      );
    }
    final metadata = buildDidlLiteMetadata(
      title: streams.title,
      streamUrl: targetUrl,
      contentType: streams.contentType,
    );
    await _soapAction(
      ep.controlUrl,
      'urn:schemas-upnp-org:service:AVTransport:1',
      'SetAVTransportURI',
      '<InstanceID>0</InstanceID>'
          '<CurrentURI>${escapeXml(targetUrl)}</CurrentURI>'
          '<CurrentURIMetaData>${escapeXml(metadata)}</CurrentURIMetaData>',
    );
    await _soapAction(
      ep.controlUrl,
      'urn:schemas-upnp-org:service:AVTransport:1',
      'Play',
      '<InstanceID>0</InstanceID><Speed>1</Speed>',
    );
    if (position != null && position.inSeconds > 1) {
      await _soapAction(
        ep.controlUrl,
        'urn:schemas-upnp-org:service:AVTransport:1',
        'Seek',
        '<InstanceID>0</InstanceID><Unit>REL_TIME</Unit>'
            '<Target>${formatUpnpTime(position)}</Target>',
      );
    }
  }

  Future<void> control({
    required String deviceId,
    required String action,
    double? value,
  }) async {
    if (deviceId.startsWith('cast:')) {
      await _castControl(deviceId: deviceId, action: action, value: value);
      return;
    }
    final ep = _dlnaCache[deviceId];
    if (ep == null) {
      throw Exception('Device $deviceId is no longer available on this Wi-Fi');
    }
    switch (action) {
      case 'play':
        await _soapAction(
          ep.controlUrl,
          'urn:schemas-upnp-org:service:AVTransport:1',
          'Play',
          '<InstanceID>0</InstanceID><Speed>1</Speed>',
        );
      case 'pause':
        await _soapAction(
          ep.controlUrl,
          'urn:schemas-upnp-org:service:AVTransport:1',
          'Pause',
          '<InstanceID>0</InstanceID>',
        );
      case 'stop':
        await _soapAction(
          ep.controlUrl,
          'urn:schemas-upnp-org:service:AVTransport:1',
          'Stop',
          '<InstanceID>0</InstanceID>',
        );
      case 'seek':
        final pos = Duration(milliseconds: ((value ?? 0) * 1000).round());
        await _soapAction(
          ep.controlUrl,
          'urn:schemas-upnp-org:service:AVTransport:1',
          'Seek',
          '<InstanceID>0</InstanceID><Unit>REL_TIME</Unit>'
              '<Target>${formatUpnpTime(pos)}</Target>',
        );
      case 'volume':
        if (ep.renderingControlUrl != null) {
          final vol = (value ?? 50).round().clamp(0, 100);
          await _soapAction(
            ep.renderingControlUrl!,
            'urn:schemas-upnp-org:service:RenderingControl:1',
            'SetVolume',
            '<InstanceID>0</InstanceID><Channel>Master</Channel>'
                '<DesiredVolume>$vol</DesiredVolume>',
          );
        }
      case 'mute':
        if (ep.renderingControlUrl != null) {
          final muted = (value ?? 1) != 0 ? '1' : '0';
          await _soapAction(
            ep.renderingControlUrl!,
            'urn:schemas-upnp-org:service:RenderingControl:1',
            'SetMute',
            '<InstanceID>0</InstanceID><Channel>Master</Channel>'
                '<DesiredMute>$muted</DesiredMute>',
          );
        }
    }
  }

  Future<CastPlaybackStatus?> status(String deviceId) async {
    if (deviceId.startsWith('cast:')) {
      final session = _castSessions[deviceId];
      if (session == null) return null;
      try {
        await session.request('urn:x-cast:com.google.cast.media', {
          'type': 'GET_STATUS',
        }, destinationId: session.transportId);
        final st = session.lastMediaStatus;
        if (st == null) return null;
        final rawState = (st['playerState'] ?? 'UNKNOWN').toString();
        final state = switch (rawState) {
          'PLAYING' => 'playing',
          'PAUSED' => 'paused',
          'BUFFERING' => 'buffering',
          'IDLE' => 'stopped',
          _ => 'unknown',
        };
        final posSec = (st['currentTime'] as num?)?.toDouble() ?? 0.0;
        final durSec =
            ((st['media'] as Map?)?['duration'] as num?)?.toDouble() ?? 0.0;
        return CastPlaybackStatus(
          state: state,
          position: Duration(milliseconds: (posSec * 1000).round()),
          duration: Duration(milliseconds: (durSec * 1000).round()),
          filename: _activeFilename,
        );
      } catch (_) {
        return null;
      }
    }

    final ep = _dlnaCache[deviceId];
    if (ep == null) return null;
    try {
      final tXml = await _soapAction(
        ep.controlUrl,
        'urn:schemas-upnp-org:service:AVTransport:1',
        'GetTransportInfo',
        '<InstanceID>0</InstanceID>',
      );
      final pXml = await _soapAction(
        ep.controlUrl,
        'urn:schemas-upnp-org:service:AVTransport:1',
        'GetPositionInfo',
        '<InstanceID>0</InstanceID>',
      );
      final rawState = extractXmlText(tXml, 'CurrentTransportState') ?? '';
      final state = switch (rawState.toUpperCase()) {
        'PLAYING' => 'playing',
        'PAUSED_PLAYBACK' => 'paused',
        'TRANSITIONING' => 'buffering',
        'STOPPED' || 'NO_MEDIA_PRESENT' => 'stopped',
        _ => 'unknown',
      };
      final pos = parseUpnpTime(extractXmlText(pXml, 'RelTime') ?? '0:00:00');
      final dur = parseUpnpTime(
        extractXmlText(pXml, 'TrackDuration') ?? '0:00:00',
      );
      return CastPlaybackStatus(
        state: state,
        position: pos,
        duration: dur,
        filename: _activeFilename,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _castPlay({
    required CastDevice device,
    required CastStreamUrls streams,
    Duration? position,
  }) async {
    final host = device.host;
    if (host.isEmpty) {
      throw Exception('Chromecast ${device.name} has no reachable LAN IP');
    }
    await _castSessions.remove(device.id)?.close();
    final socket = await SecureSocket.connect(
      host,
      8009,
      timeout: const Duration(seconds: 5),
      onBadCertificate: (_) => true,
    );
    final session = _CastTransportSession(socket, 'receiver-0');
    session.send(
      'urn:x-cast:com.google.cast.tp.connection',
      '{"type":"CONNECT"}',
      destinationId: 'receiver-0',
    );
    final launchResp = await session.request(
      'urn:x-cast:com.google.cast.receiver',
      {'type': 'LAUNCH', 'appId': defaultMediaReceiverAppId},
      destinationId: 'receiver-0',
    );
    final apps = (launchResp['status'] as Map?)?['applications'] as List?;
    final transportId = (apps?.firstOrNull as Map?)?['transportId']?.toString();
    if (transportId == null || transportId.isEmpty) {
      await session.close();
      throw Exception('Chromecast failed to launch Default Media Receiver');
    }

    session.transportId = transportId;
    _castSessions[device.id] = session;
    session.send(
      'urn:x-cast:com.google.cast.tp.connection',
      '{"type":"CONNECT"}',
      destinationId: transportId,
    );

    final useHls =
        streams.hlsReady &&
        streams.hlsUrl != null &&
        streams.hlsUrl!.isNotEmpty;
    final contentUrl = useHls ? streams.hlsUrl! : streams.directUrl;
    final contentType = useHls ? 'application/x-mpegURL' : streams.contentType;

    final tracks = [
      for (var i = 0; i < streams.subtitles.length; i++)
        {
          'trackId': i + 1,
          'type': 'TEXT',
          'trackContentId': streams.subtitles[i].url,
          'trackContentType': 'text/vtt',
          'name': streams.subtitles[i].label,
          'language': streams.subtitles[i].lang,
          'subtype': 'SUBTITLES',
        },
    ];

    await session.request('urn:x-cast:com.google.cast.media', {
      'type': 'LOAD',
      'autoplay': true,
      'currentTime': (position?.inMilliseconds ?? 0) / 1000.0,
      'media': {
        'contentId': contentUrl,
        'contentType': contentType,
        'streamType': 'BUFFERED',
        'metadata': {'metadataType': 0, 'title': streams.title},
        if (tracks.isNotEmpty) 'tracks': tracks,
      },
    }, destinationId: transportId);
  }

  Future<void> _castControl({
    required String deviceId,
    required String action,
    double? value,
  }) async {
    final session = _castSessions[deviceId];
    if (session == null) {
      throw Exception('No active Chromecast session');
    }
    switch (action) {
      case 'play':
        await session.request('urn:x-cast:com.google.cast.media', {
          'type': 'PLAY',
          'mediaSessionId': session.mediaSessionId,
        }, destinationId: session.transportId);
      case 'pause':
        await session.request('urn:x-cast:com.google.cast.media', {
          'type': 'PAUSE',
          'mediaSessionId': session.mediaSessionId,
        }, destinationId: session.transportId);
      case 'stop':
        await session.request('urn:x-cast:com.google.cast.receiver', {
          'type': 'STOP',
          'sessionId': session.transportId,
        }, destinationId: 'receiver-0');
        await _castSessions.remove(deviceId)?.close();
      case 'seek':
        await session.request('urn:x-cast:com.google.cast.media', {
          'type': 'SEEK',
          'mediaSessionId': session.mediaSessionId,
          'currentTime': value ?? 0.0,
        }, destinationId: session.transportId);
      case 'volume':
        await session.request('urn:x-cast:com.google.cast.receiver', {
          'type': 'SET_VOLUME',
          'volume': {'level': ((value ?? 50) / 100.0).clamp(0.0, 1.0)},
        }, destinationId: 'receiver-0');
      case 'mute':
        await session.request('urn:x-cast:com.google.cast.receiver', {
          'type': 'SET_VOLUME',
          'volume': {'muted': (value ?? 1) != 0},
        }, destinationId: 'receiver-0');
    }
  }

  Future<String> _soapAction(
    String controlUrl,
    String serviceUrn,
    String action,
    String innerXml,
  ) async {
    final envelope = buildSoapEnvelope(serviceUrn, action, innerXml);
    final resp = await _http.post<String>(
      controlUrl,
      data: envelope,
      options: Options(
        headers: {
          'Content-Type': 'text/xml; charset="utf-8"',
          'SOAPACTION': '"$serviceUrn#$action"',
        },
        responseType: ResponseType.plain,
      ),
    );
    return resp.data ?? '';
  }
}

/// Extract the `LOCATION:` header from a raw SSDP UDP response.
String? extractSsdpLocation(String raw) {
  for (final line in LineSplitter.split(raw)) {
    final idx = line.indexOf(':');
    if (idx <= 0) continue;
    final key = line.substring(0, idx).trim().toLowerCase();
    if (key == 'location') {
      return line.substring(idx + 1).trim();
    }
  }
  return null;
}

/// Parse a UPnP device description XML document into a [LocalDlnaEndpoint].
LocalDlnaEndpoint? parseDlnaDeviceXml(String location, String xml) {
  final base = Uri.tryParse(location);
  if (base == null) return null;
  final name = extractXmlText(xml, 'friendlyName') ?? 'DLNA TV';
  final model = extractXmlText(xml, 'modelName') ?? '';
  final udn = extractXmlText(xml, 'UDN') ?? base.host;

  String? avControl;
  String? rcControl;
  final serviceBlocks = RegExp(
    r'<service\b[^>]*>([\s\S]*?)</service>',
    caseSensitive: false,
  ).allMatches(xml);
  for (final m in serviceBlocks) {
    final block = m.group(1) ?? '';
    final st = extractXmlText(block, 'serviceType') ?? '';
    final cu = extractXmlText(block, 'controlURL');
    if (cu == null || cu.isEmpty) continue;
    final resolved = base.resolve(cu).toString();
    if (st.contains('AVTransport')) {
      avControl = resolved;
    } else if (st.contains('RenderingControl')) {
      rcControl = resolved;
    }
  }

  if (avControl == null) return null;
  return LocalDlnaEndpoint(
    device: CastDevice(
      id: 'dlna:$udn',
      name: name,
      kind: 'dlna',
      model: model,
      host: base.host,
    ),
    controlUrl: avControl,
    renderingControlUrl: rcControl,
  );
}

String? extractXmlText(String xml, String tag) {
  final m = RegExp(
    '<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
    caseSensitive: false,
  ).firstMatch(xml);
  return m?.group(1)?.trim();
}

String buildSoapEnvelope(String serviceUrn, String action, String innerXml) {
  return '<?xml version="1.0" encoding="utf-8"?>'
      '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
      's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
      '<s:Body><u:$action xmlns:u="$serviceUrn">$innerXml</u:$action></s:Body>'
      '</s:Envelope>';
}

String buildDidlLiteMetadata({
  required String title,
  required String streamUrl,
  required String contentType,
}) {
  return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
      '<item id="0" parentID="-1" restricted="1">'
      '<dc:title>${escapeXml(title)}</dc:title>'
      '<upnp:class>object.item.videoItem</upnp:class>'
      '<res protocolInfo="http-get:*:$contentType:${LocalLanCastClient.dlnaContentFeatures}">'
      '${escapeXml(streamUrl)}</res>'
      '</item></DIDL-Lite>';
}

String escapeXml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String formatUpnpTime(Duration d) {
  final total = d.inSeconds.clamp(0, 359999);
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

Duration parseUpnpTime(String raw) {
  final parts = raw.trim().split(':');
  if (parts.length != 3) return Duration.zero;
  final h = int.tryParse(parts[0]) ?? 0;
  final m = int.tryParse(parts[1]) ?? 0;
  final s = (double.tryParse(parts[2]) ?? 0).round();
  return Duration(hours: h, minutes: m, seconds: s);
}

class DecodedCastMessage {
  final String sourceId;
  final String destinationId;
  final String namespace;
  final Map<String, dynamic> payload;

  const DecodedCastMessage({
    required this.sourceId,
    required this.destinationId,
    required this.namespace,
    required this.payload,
  });
}

/// Minimal CastV2 protobuf wire codec (`extensions.api.cast_channel.CastMessage`).
class CastV2Codec {
  static Uint8List encode({
    required String sourceId,
    required String destinationId,
    required String namespace,
    required String payloadUtf8,
  }) {
    final msg = BytesBuilder();
    _writeVarintField(msg, 1, 0); // protocol_version = CASTV2_1_0
    _writeStringField(msg, 2, sourceId);
    _writeStringField(msg, 3, destinationId);
    _writeStringField(msg, 4, namespace);
    _writeVarintField(msg, 5, 0); // payload_type = STRING
    _writeStringField(msg, 6, payloadUtf8);

    final body = msg.takeBytes();
    final framed = BytesBuilder();
    final len = body.length;
    framed.addByte((len >> 24) & 0xFF);
    framed.addByte((len >> 16) & 0xFF);
    framed.addByte((len >> 8) & 0xFF);
    framed.addByte(len & 0xFF);
    framed.add(body);
    return framed.takeBytes();
  }

  static DecodedCastMessage? decode(Uint8List data) {
    var offset = 0;
    var sourceId = '';
    var destinationId = '';
    var namespace = '';
    var payloadStr = '';

    while (offset < data.length) {
      final (tag, nextOffset) = _readVarint(data, offset);
      offset = nextOffset;
      final fieldNum = tag >> 3;
      final wireType = tag & 0x7;
      if (wireType == 0) {
        final (_, o2) = _readVarint(data, offset);
        offset = o2;
      } else if (wireType == 2) {
        final (len, o2) = _readVarint(data, offset);
        offset = o2;
        if (offset + len > data.length) return null;
        final slice = data.sublist(offset, offset + len);
        offset += len;
        final str = utf8.decode(slice, allowMalformed: true);
        switch (fieldNum) {
          case 2:
            sourceId = str;
          case 3:
            destinationId = str;
          case 4:
            namespace = str;
          case 6:
            payloadStr = str;
        }
      } else {
        return null;
      }
    }

    if (namespace.isEmpty || payloadStr.isEmpty) return null;
    try {
      final parsed = jsonDecode(payloadStr);
      if (parsed is! Map) return null;
      return DecodedCastMessage(
        sourceId: sourceId,
        destinationId: destinationId,
        namespace: namespace,
        payload: Map<String, dynamic>.from(parsed),
      );
    } catch (_) {
      return null;
    }
  }

  static void _writeVarintField(BytesBuilder out, int fieldNumber, int value) {
    _writeVarint(out, (fieldNumber << 3) | 0);
    _writeVarint(out, value);
  }

  static void _writeStringField(
    BytesBuilder out,
    int fieldNumber,
    String value,
  ) {
    final bytes = utf8.encode(value);
    _writeVarint(out, (fieldNumber << 3) | 2);
    _writeVarint(out, bytes.length);
    out.add(bytes);
  }

  static void _writeVarint(BytesBuilder out, int value) {
    var v = value;
    while (true) {
      if ((v & ~0x7F) == 0) {
        out.addByte(v);
        return;
      }
      out.addByte((v & 0x7F) | 0x80);
      v >>= 7;
    }
  }

  static (int, int) _readVarint(Uint8List data, int start) {
    var result = 0;
    var shift = 0;
    var i = start;
    while (i < data.length) {
      final b = data[i++];
      result |= (b & 0x7F) << shift;
      if ((b & 0x80) == 0) return (result, i);
      shift += 7;
    }
    return (result, i);
  }
}
