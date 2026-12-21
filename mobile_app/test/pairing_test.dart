import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:father_system_home/core/api_client.dart';
import 'package:father_system_home/core/config_storage.dart';
import 'package:father_system_home/core/paired_transport.dart';
import 'package:father_system_home/models/pairing_link.dart';
import 'package:father_system_home/models/system_models.dart';
import 'package:father_system_home/services/system_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('network failures switch both the snapshot and socket to LAN', () async {
    FlutterSecureStorage.setMockInitialValues({});
    for (final error in [
      const SocketException('Connection unavailable'),
      TimeoutException('Timed out'),
    ]) {
      final opened = <ConnectionConfig>[];
      final liveStreams = <ConnectionConfig>[];
      final socket = _TestSocket();
      final controller = SystemController(
        createApi: (config) {
          opened.add(config);
          return _TestPairingApi(
            config.remotePairing == null ? null : error,
            () {
              liveStreams.add(config);
              return socket;
            },
          );
        },
      );
      try {
        await controller.updateConfig(_remoteProfile());
        expect(opened.map((profile) => profile.normalizedBaseUrl), [
          'https://controller.example.test',
          'https://192.168.50.20:8443',
        ]);
        expect(controller.connectionStatus, ConnectionStatus.connected);
        expect(liveStreams.single, same(opened.last));
      } finally {
        await controller.disconnect();
        controller.dispose();
        await socket.messages.close();
      }
    }
  });

  test('authentication and TLS failures retain the remote error', () async {
    FlutterSecureStorage.setMockInitialValues({});
    const denied =
        'Cloudflare could not authenticate this connection. Scan a new setup QR on the home network.';
    const pairAgain = 'This connection needs a new setup QR.';
    for (final (error, message) in [
      (const ApiException('Redirect', statusCode: 302), denied),
      (const ApiException('Revoked', statusCode: 401), pairAgain),
      (const ApiException('Forbidden', statusCode: 403), denied),
      (const TlsException('Untrusted certificate'), pairAgain),
    ]) {
      final opened = <ConnectionConfig>[];
      final controller = SystemController(
        createApi: (config) {
          opened.add(config);
          return _TestPairingApi(
            error,
            () => throw StateError('Unexpected socket'),
          );
        },
      );
      try {
        await controller.updateConfig(_remoteProfile());
        expect(opened.single.remotePairing, isNotNull);
        expect(controller.lastError, message);
      } finally {
        await controller.disconnect();
        controller.dispose();
      }
    }
  });

  test('paired HTTP client connects with only the supplied TLS trust', () async {
    final temp = await Directory.systemTemp.createTemp('controller-tls-');
    addTearDown(() => temp.delete(recursive: true));
    final cert = '${temp.path}/cert.pem';
    final key = '${temp.path}/key.pem';
    final ca = '${temp.path}/ca.pem';
    final caKey = '${temp.path}/ca-key.pem';
    final csr = '${temp.path}/request.pem';
    final extensions = File('${temp.path}/extensions.conf');
    await extensions.writeAsString(
      'subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n'
      'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\n',
    );
    await _openssl([
      'req',
      '-x509',
      '-newkey',
      'ec',
      '-pkeyopt',
      'ec_paramgen_curve:prime256v1',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=Fixture authority',
      '-addext',
      'basicConstraints=critical,CA:TRUE',
      '-addext',
      'keyUsage=critical,keyCertSign,cRLSign',
      '-keyout',
      caKey,
      '-out',
      ca,
    ]);
    await _openssl([
      'req',
      '-new',
      '-newkey',
      'ec',
      '-pkeyopt',
      'ec_paramgen_curve:prime256v1',
      '-nodes',
      '-subj',
      '/CN=Fixture controller',
      '-keyout',
      key,
      '-out',
      csr,
    ]);
    await _openssl([
      'x509',
      '-req',
      '-in',
      csr,
      '-CA',
      ca,
      '-CAkey',
      caKey,
      '-CAcreateserial',
      '-days',
      '1',
      '-extfile',
      extensions.path,
      '-out',
      cert,
    ]);
    final context =
        SecurityContext()
          ..useCertificateChain(cert)
          ..usePrivateKey(key);
    final listener = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    addTearDown(() => listener.close(force: true));
    listener.listen((request) {
      if (request.uri.path == '/access') {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(
            HttpHeaders.locationHeader,
            'https://login.example.test',
          );
        request.response.close();
        return;
      }
      request.response.write('connected');
      request.response.close();
    });
    final encoded =
        (await File(ca).readAsLines())
            .where((line) => line.isNotEmpty && !line.startsWith('-----'))
            .join();
    final uri = Uri.parse('https://127.0.0.1:${listener.port}');
    final client = HttpOverrides.runWithHttpOverrides(
      () => PairedHttpClient(trustedControllerClient(uri, encoded)),
      _RealHttpOverrides(),
    );
    addTearDown(client.close);
    expect((await client.get(uri)).body, 'connected');
    final trustedRoots = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates(ca);
    final remoteClient = HttpOverrides.runWithHttpOverrides(
      () => PairedHttpClient(remoteControllerClient(uri, trust: trustedRoots)),
      _RealHttpOverrides(),
    );
    addTearDown(remoteClient.close);
    expect((await remoteClient.get(uri)).body, 'connected');
    expect((await remoteClient.get(uri.resolve('/access'))).statusCode, 302);
  });

  test(
    'pairing only accepts a private HTTPS controller and rejects duplicate fields',
    () {
      final cert = base64Url
          .encode(List<int>.filled(360, 1))
          .replaceAll('=', '');
      final code = 'x' * 32;
      final qr =
          'fatherhome://pair?v=1&host=192.168.50.20&port=8443&cert=$cert&code=$code';
      final link = PairingLink.parse(qr);
      expect(link.controller.toString(), 'https://192.168.50.20:8443');
      expect(link.certificate, cert);
      expect(
        () => PairingLink.parse(qr.replaceFirst('192.168.50.20', '1.1.1.1')),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse('$qr&host=10.0.0.1'),
        throwsFormatException,
      );
      expect(
        () => PairingLink.parse(qr.replaceFirst('fatherhome:', 'https:')),
        throwsFormatException,
      );
    },
  );

  test('saved pairing keeps the manual connection available', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final store = ConfigStorage();
    const remote = ConnectionConfig(
      baseUrl: 'https://controller.example',
      apiKey: 'test-api-key',
      cfAccessClientId: 'test-client-id',
      cfAccessClientSecret: 'test-client-secret',
      defaultSnoozeMinutes: 5,
      deviceName: 'Test device',
    );
    await store.save(remote);
    const local = ConnectionConfig(
      baseUrl: 'https://192.168.50.20:8443',
      apiKey: 'test-local-key',
      cfAccessClientId: '',
      cfAccessClientSecret: '',
      defaultSnoozeMinutes: 10,
      deviceName: 'Test device',
      localCertificate: 'test-cert',
    );
    await store.save(local);
    expect((await store.load()).localCertificate, 'test-cert');
    final savedRemote = await store.loadManual();
    expect(savedRemote.cfAccessClientSecret, 'test-client-secret');
    expect(savedRemote.defaultSnoozeMinutes, 10);
    await store.save(savedRemote);
    expect((await store.load()).isPaired, false);
  });

  test(
    'remote pairing retains the pinned LAN fallback and scopes its headers',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final store = ConfigStorage();
      final settings = RemotePairingConfig.fromJson({
        'origin': 'https://controller.example.test',
        'cf_access_client_id': 'fixture-access-id',
        'cf_access_client_secret': 'fixture-access-secret',
      });
      const lan = 'https://192.168.50.20:8443';
      await store.save(
        ConnectionConfig(
          baseUrl: lan,
          apiKey: 'fixture-paired-token',
          cfAccessClientId: '',
          cfAccessClientSecret: '',
          localCertificate: 'fixture-certificate',
          defaultSnoozeMinutes: 5,
          deviceName: 'Phone',
          remotePairing: settings,
        ),
      );
      final remote = await store.load();
      expect(remote.isPaired, isTrue);
      expect(remote.normalizedBaseUrl, 'https://controller.example.test');
      expect(remote.wsUri.toString(), 'wss://controller.example.test/ws');
      expect(
        remote.buildHeaders()['CF-Access-Client-Secret'],
        'fixture-access-secret',
      );
      final local = remote.forLocalPairing();
      expect(local.normalizedBaseUrl, lan);
      expect(local.localCertificate, 'fixture-certificate');
      expect(local.buildHeaders(), isNot(contains('CF-Access-Client-Secret')));
      expect(local.buildHeaders()['X-API-Key'], 'fixture-paired-token');
      expect((await store.loadManual()).isConfigured, isFalse);
      final client = HttpOverrides.runWithHttpOverrides(
        () => remoteControllerClient(Uri.parse(remote.normalizedBaseUrl)),
        _RealHttpOverrides(),
      );
      addTearDown(() => client.close(force: true));
      expect(
        () => client.getUrl(Uri.parse('https://elsewhere.example.test')),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test(
    'damaged remote settings keep the original paired certificate and token',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'fh_paired_controller': jsonEncode({
          'origin': 'https://192.168.50.20:8443',
          'token': 'fixture-paired-token',
          'certificate': 'fixture-certificate',
          'remote': {'origin': 'http://incorrect.example.test'},
        }),
      });
      final profile = await ConfigStorage().load();
      expect(profile.remotePairing, isNull);
      expect(profile.localCertificate, 'fixture-certificate');
      expect(profile.apiKey, 'fixture-paired-token');
      expect(profile.normalizedBaseUrl, 'https://192.168.50.20:8443');
    },
  );
}

ConnectionConfig _remoteProfile() => ConnectionConfig(
  baseUrl: 'https://192.168.50.20:8443',
  apiKey: 'fixture-paired-token',
  cfAccessClientId: '',
  cfAccessClientSecret: '',
  localCertificate: 'fixture-certificate',
  defaultSnoozeMinutes: 5,
  deviceName: 'Phone',
  remotePairing: RemotePairingConfig.fromJson({
    'origin': 'https://controller.example.test',
    'cf_access_client_id': 'fixture-access-id',
    'cf_access_client_secret': 'fixture-access-secret',
  }),
);

class _TestPairingApi extends Fake implements PiApiClient {
  _TestPairingApi(this.failure, this.openStream);

  final Exception? failure;
  final WebSocketChannel Function() openStream;

  @override
  Future<SystemSnapshot> fetchSnapshot() async {
    if (failure case final error?) throw error;
    return SystemSnapshot.fromJson({});
  }

  @override
  WebSocketChannel connectWebSocket() => openStream();

  @override
  void close() {}
}

class _TestSocket extends Fake implements WebSocketChannel {
  final messages = StreamController<dynamic>.broadcast();

  @override
  Stream<dynamic> get stream => messages.stream;
}

class _RealHttpOverrides extends HttpOverrides {}

Future<void> _openssl(List<String> args) async {
  final process = await Process.run('openssl', args);
  expect(process.exitCode, 0, reason: process.stderr.toString());
}
