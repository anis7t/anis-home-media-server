import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_server_client/core/api/api_client.dart';
import 'package:media_server_client/core/api/api_interceptors.dart';
import 'package:media_server_client/core/storage/device_identity_service.dart';
import 'package:media_server_client/features/cast/data/local/local_lan_cast_client.dart';
import 'package:media_server_client/features/cast/data/repositories/cast_repository.dart';
import 'package:media_server_client/features/cast/domain/models/cast_device.dart';

import 'cast_repository_test.dart' show MockSecureStorage;

class _FakeLocalLanCastClient extends LocalLanCastClient {
  CastDiscovery nextDiscovery;
  CastDevice? playedDevice;
  CastStreamUrls? playedStreams;
  Duration? playedPosition;
  final List<String> controlCalls = [];

  _FakeLocalLanCastClient(this.nextDiscovery);

  @override
  Future<CastDiscovery> discover({bool refresh = false}) async => nextDiscovery;

  @override
  Future<void> play({
    required CastDevice device,
    required CastStreamUrls streams,
    Duration? position,
  }) async {
    playedDevice = device;
    playedStreams = streams;
    playedPosition = position;
  }

  @override
  Future<void> control({
    required String deviceId,
    required String action,
    double? value,
  }) async {
    controlCalls.add('$deviceId:$action:${value ?? ''}');
  }

  @override
  Future<CastPlaybackStatus?> status(String deviceId) async =>
      const CastPlaybackStatus(
        state: 'playing',
        position: Duration(seconds: 42),
        duration: Duration(minutes: 90),
        filename: 'sample.mp4',
      );
}

void main() {
  group('LocalLanCastClient & client-driven casting', () {
    test(
      'extractSsdpLocation parses case-insensitive SSDP LOCATION header',
      () {
        const raw =
            'HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\n'
            'location: http://192.168.1.40:9197/dmr\r\nUSN: uuid:123\r\n\r\n';
        expect(extractSsdpLocation(raw), 'http://192.168.1.40:9197/dmr');
      },
    );

    test(
      'parseDlnaDeviceXml extracts friendlyName, model, and control URLs',
      () {
        const xml = '''
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <friendlyName>Samsung Living Room</friendlyName>
    <modelName>UA43DU7000</modelName>
    <UDN>uuid:samsung-tv-1</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/upnp/control/AVTransport1</controlURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <controlURL>/upnp/control/RenderingControl1</controlURL>
      </service>
    </serviceList>
  </device>
</root>''';
        final ep = parseDlnaDeviceXml('http://192.168.1.40:9197/dmr.xml', xml)!;
        expect(ep.device.id, 'dlna:uuid:samsung-tv-1');
        expect(ep.device.name, 'Samsung Living Room');
        expect(ep.device.model, 'UA43DU7000');
        expect(ep.device.host, '192.168.1.40');
        expect(
          ep.controlUrl,
          'http://192.168.1.40:9197/upnp/control/AVTransport1',
        );
        expect(
          ep.renderingControlUrl,
          'http://192.168.1.40:9197/upnp/control/RenderingControl1',
        );
      },
    );

    test('CastV2Codec round-trips CastMessage protobuf frames', () {
      final encoded = CastV2Codec.encode(
        sourceId: 'sender-0',
        destinationId: 'transport-42',
        namespace: 'urn:x-cast:com.google.cast.media',
        payloadUtf8: '{"type":"LOAD","requestId":7}',
      );
      // Strip 4-byte length prefix before decode.
      final decoded = CastV2Codec.decode(encoded.sublist(4))!;
      expect(decoded.sourceId, 'sender-0');
      expect(decoded.destinationId, 'transport-42');
      expect(decoded.namespace, 'urn:x-cast:com.google.cast.media');
      expect(decoded.payload['type'], 'LOAD');
      expect(decoded.payload['requestId'], 7);
    });

    test('buildDidlLiteMetadata includes DLNA seekable contentFeatures', () {
      final xml = buildDidlLiteMetadata(
        title: 'Inception & Friends',
        streamUrl: 'https://d123.cloudfront.net/Inception.mp4?Expires=1',
        contentType: 'video/mp4',
      );
      expect(xml, contains('Inception &amp; Friends'));
      expect(xml, contains('DLNA.ORG_OP=01'));
      expect(
        xml,
        contains('https://d123.cloudfront.net/Inception.mp4?Expires=1'),
      );
    });

    test('isRemoteServerUrl distinguishes AWS/public URLs from local LAN', () {
      expect(
        CastRepository.isRemoteServerUrl('http://127.0.0.1:8000'),
        isFalse,
      );
      expect(
        CastRepository.isRemoteServerUrl('http://localhost:8000'),
        isFalse,
      );
      expect(
        CastRepository.isRemoteServerUrl('http://192.168.1.10:8000'),
        isFalse,
      );
      expect(CastRepository.isRemoteServerUrl('http://10.0.0.5:8000'), isFalse);
      expect(
        CastRepository.isRemoteServerUrl('https://staging.example.com'),
        isTrue,
      );
      expect(
        CastRepository.isRemoteServerUrl('https://media.anisparvez.in'),
        isTrue,
      );
    });

    test('CastRepository uses LocalLanCastClient + /api/cast/stream-urls on remote AWS hosts', () async {
      final deviceService = DeviceIdentityService(
        secureStorage: MockSecureStorage(),
      );
      final dio = Dio(BaseOptions(baseUrl: 'https://staging.example.com'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.path, '/api/cast/stream-urls/Action/My%20Hero.mp4');
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'ok': true,
                  'filename': 'Action/My Hero.mp4',
                  'title': 'My Hero',
                  'direct_url': 'https://d123.cloudfront.net/Action/My%20Hero.mp4?Signature=abc',
                  'hls_url': 'https://staging.example.com/hls/Action/My%20Hero.mp4/master.m3u8',
                  'hls_ready': false,
                  'content_type': 'video/mp4',
                  'subtitles': [
                    {
                      'label': 'English',
                      'lang': 'en',
                      'url': 'https://staging.example.com/subtitles/Action/My%20Hero.mp4/My%20Hero_en_1.vtt',
                    },
                  ],
                },
              ),
            );
          },
        ),
      );
      final apiClient = ApiClient(
        baseUrl: 'https://staging.example.com',
        authInterceptor: DeviceAuthInterceptor(deviceService),
        customDio: dio,
      );
      const tv = CastDevice(
        id: 'dlna:uuid:tv',
        name: 'Living Room TV',
        kind: 'dlna',
        host: '192.168.1.40',
      );
      final fakeLocal = _FakeLocalLanCastClient(
        const CastDiscovery(devices: [tv], scanning: false),
      );
      final repo = CastRepository(apiClient, null, fakeLocal);

      final discovery = await repo.discover(refresh: true);
      expect(discovery.devices.single.id, 'dlna:uuid:tv');

      await repo.play(
        deviceId: 'dlna:uuid:tv',
        filename: 'Action/My Hero.mp4',
        position: const Duration(seconds: 75),
      );
      expect(fakeLocal.playedDevice?.id, 'dlna:uuid:tv');
      expect(
        fakeLocal.playedStreams?.directUrl,
        'https://d123.cloudfront.net/Action/My%20Hero.mp4?Signature=abc',
      );
      expect(fakeLocal.playedPosition, const Duration(seconds: 75));

      await repo.control(deviceId: 'dlna:uuid:tv', action: 'pause');
      expect(fakeLocal.controlCalls.single, 'dlna:uuid:tv:pause:');

      final st = await repo.status('dlna:uuid:tv');
      expect(st?.isPlaying, isTrue);
      expect(st?.position, const Duration(seconds: 42));
    });
  });
}
