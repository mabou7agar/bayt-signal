import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/controller_admin_models.dart';
import '../models/pairing_link.dart';
import '../models/sensor_management.dart';
import '../models/system_models.dart';
import 'config_storage.dart';
import 'paired_transport.dart';

class ApiException implements Exception {
  final int? statusCode;
  final String message;

  const ApiException(this.message, {this.statusCode});

  @override
  String toString() =>
      statusCode != null ? 'HTTP $statusCode: $message' : message;
}

class PiApiClient {
  final ConnectionConfig config;
  final http.Client _http;
  final HttpClient? _pairedIo;

  factory PiApiClient(ConnectionConfig config, {http.Client? httpClient}) {
    final certificate = config.localCertificate;
    final pairedIo =
        config.remotePairing != null
            ? remoteControllerClient(Uri.parse(config.normalizedBaseUrl))
            : certificate == null
            ? null
            : trustedControllerClient(
              Uri.parse(config.normalizedBaseUrl),
              certificate,
            );
    return PiApiClient._(
      config,
      httpClient ??
          (pairedIo == null ? http.Client() : PairedHttpClient(pairedIo)),
      pairedIo,
    );
  }

  PiApiClient._(this.config, this._http, this._pairedIo);

  Uri _uri(String path) => Uri.parse('${config.normalizedBaseUrl}$path');

  Future<Map<String, dynamic>> _handleMapResponse(http.Response res) async {
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (res.statusCode == 204) return {};
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    String detail = res.body;
    try {
      final parsed = jsonDecode(res.body);
      if (parsed is Map && parsed['detail'] != null) {
        detail = parsed['detail'].toString();
      }
    } catch (_) {}
    throw ApiException(detail, statusCode: res.statusCode);
  }

  static Future<({String token, RemotePairingConfig? remote})> redeemPairing(
    PairingLink link,
  ) async {
    final client = PairedHttpClient(
      trustedControllerClient(link.controller, link.certificate),
    );
    try {
      final response = await client
          .post(
            link.controller.resolve('/api/v1/pairing/redeem'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'code': link.code, 'include_remote': true}),
          )
          .timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) {
        throw ApiException(
          'Pairing request failed',
          statusCode: response.statusCode,
        );
      }
      final value = jsonDecode(response.body);
      final token = value is Map<String, dynamic> ? value['token'] : null;
      if (token is! String || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token)) {
        throw const FormatException('Invalid pairing response');
      }
      final remote = (value as Map<String, dynamic>)['remote'];
      return (token: token, remote: RemotePairingConfig.readOptional(remote));
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> checkHealth() async {
    final res = await _http
        .get(_uri('/health'), headers: config.buildHeaders(jsonContent: false))
        .timeout(const Duration(seconds: 8));
    return _handleMapResponse(res);
  }

  Future<SystemSnapshot> fetchSnapshot() async {
    final res = await _http
        .get(
          _uri('/api/state'),
          headers: config.buildHeaders(jsonContent: false),
        )
        .timeout(const Duration(seconds: 10));
    final data = await _handleMapResponse(res);
    return SystemSnapshot.fromJson(data);
  }

  Future<RelayItem> setRelay(int relayId, bool isOn) async {
    final res = await _http
        .post(
          _uri('/api/relays/$relayId'),
          headers: config.buildHeaders(),
          body: jsonEncode({'is_on': isOn}),
        )
        .timeout(const Duration(seconds: 8));
    return RelayItem.fromJson(await _handleMapResponse(res));
  }

  Future<RelayItem> renameRelay(int relayId, String name) async {
    final res = await _http
        .patch(
          _uri('/api/relays/$relayId/name'),
          headers: config.buildHeaders(),
          body: jsonEncode({'name': name}),
        )
        .timeout(const Duration(seconds: 8));
    return RelayItem.fromJson(await _handleMapResponse(res));
  }

  Future<AlarmStatus> triggerAlarm({
    String source = 'mobile_app',
    String message = 'Alarm triggered from mobile app',
  }) async {
    final res = await _http
        .post(
          _uri('/api/alarm/trigger'),
          headers: config.buildHeaders(),
          body: jsonEncode({'source': source, 'message': message}),
        )
        .timeout(const Duration(seconds: 8));
    return AlarmStatus.fromJson(await _handleMapResponse(res));
  }

  Future<AlarmStatus> snoozeAlarm({int? minutes}) async {
    final res = await _http
        .post(
          _uri('/api/alarm/snooze'),
          headers: config.buildHeaders(),
          body: jsonEncode({
            'minutes': minutes ?? config.defaultSnoozeMinutes,
            'actor': config.deviceName,
          }),
        )
        .timeout(const Duration(seconds: 8));
    return AlarmStatus.fromJson(await _handleMapResponse(res));
  }

  Future<AlarmStatus> dismissAlarm() async {
    final res = await _http
        .post(
          _uri('/api/alarm/dismiss'),
          headers: config.buildHeaders(),
          body: jsonEncode({'actor': config.deviceName}),
        )
        .timeout(const Duration(seconds: 8));
    return AlarmStatus.fromJson(await _handleMapResponse(res));
  }

  Future<AuxAlarmStatus> updateAuxAlarm({
    bool? enabled,
    int? volumePercent,
    String? audioDevice,
  }) async {
    final payload = <String, dynamic>{};
    if (enabled != null) payload['enabled'] = enabled;
    if (volumePercent != null) payload['volume_percent'] = volumePercent;
    if (audioDevice != null) payload['audio_device'] = audioDevice;

    final res = await _http
        .patch(
          _uri('/api/aux-alarm'),
          headers: config.buildHeaders(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 8));
    return AuxAlarmStatus.fromJson(await _handleMapResponse(res));
  }

  Future<Map<String, dynamic>> testAuxAlarm() async {
    final res = await _http
        .post(
          _uri('/api/aux-alarm/test'),
          headers: config.buildHeaders(jsonContent: false),
        )
        .timeout(const Duration(seconds: 10));
    return _handleMapResponse(res);
  }

  Future<SensorManagementOptions> fetchSensorOptions() async {
    final res = await _http
        .get(
          _uri('/api/v1/sensors/options'),
          headers: config.buildHeaders(jsonContent: false),
        )
        .timeout(const Duration(seconds: 8));
    return SensorManagementOptions.fromJson(await _handleMapResponse(res));
  }

  Future<void> addSensor(SensorInputConfig sensor) async {
    final res = await _http
        .post(
          _uri('/api/v1/sensors'),
          headers: config.buildHeaders(),
          body: jsonEncode(sensor.toJson()),
        )
        .timeout(const Duration(seconds: 12));
    await _handleMapResponse(res);
  }

  Future<void> removeSensor(String sensorId) async {
    final res = await _http
        .delete(
          _uri('/api/v1/sensors/${Uri.encodeComponent(sensorId)}'),
          headers: config.buildHeaders(jsonContent: false),
        )
        .timeout(const Duration(seconds: 12));
    await _handleMapResponse(res);
  }

  Future<SensorItem> updateSensor(
    String sensorId, {
    String? name,
    bool? armed,
    bool? triggersAlarm,
  }) async {
    final payload = <String, dynamic>{};
    if (name != null) payload['name'] = name;
    if (armed != null) payload['armed'] = armed;
    if (triggersAlarm != null) payload['triggers_alarm'] = triggersAlarm;

    final res = await _http
        .patch(
          _uri('/api/sensors/$sensorId'),
          headers: config.buildHeaders(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 8));
    return SensorItem.fromJson(await _handleMapResponse(res));
  }

  Future<SensorItem> simulateSensor(String sensorId, bool triggered) async {
    final res = await _http
        .post(
          _uri('/api/sensors/$sensorId/simulate'),
          headers: config.buildHeaders(),
          body: jsonEncode({'triggered': triggered}),
        )
        .timeout(const Duration(seconds: 8));
    return SensorItem.fromJson(await _handleMapResponse(res));
  }

  Future<void> registerFcmToken(String fcmToken) async {
    final platform = Platform.isIOS ? 'ios' : 'android';
    final res = await _http
        .post(
          _uri('/api/devices/register'),
          headers: config.buildHeaders(),
          body: jsonEncode({
            'token': fcmToken,
            'platform': platform,
            'device_name': config.deviceName,
          }),
        )
        .timeout(const Duration(seconds: 8));
    await _handleMapResponse(res);
  }

  Future<http.Response> _adminRequest(
    String method,
    String path, [
    Object? body,
  ]) async {
    final request = http.Request(method, _uri(path));
    request.headers.addAll(config.buildHeaders(jsonContent: body != null));
    if (body != null) request.body = jsonEncode(body);
    return _http
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 40));
  }

  Future<List<PairedPhone>> fetchPairedPhones() async {
    final response = await _adminRequest('GET', '/api/v1/pairing/devices');
    if (response.statusCode != 200) await _handleMapResponse(response);
    final currentId = response.headers['x-current-paired-phone'];
    return (jsonDecode(response.body) as List)
        .cast<Map<String, dynamic>>()
        .map((phone) => PairedPhone.fromJson(phone, currentId: currentId))
        .toList();
  }

  Future<PairedPhone> savePhoneGrant(String id, PhoneGrant grant) async {
    final response = await _adminRequest(
      'PUT',
      '/api/v1/pairing/devices/${Uri.encodeComponent(id)}',
      grant.toJson(),
    );
    return PairedPhone.fromJson(await _handleMapResponse(response));
  }

  Future<PhoneInvitation> invitePhone(String label) async {
    final response = await _adminRequest(
      'POST',
      '/api/v1/pairing/invitations',
      {'label': label},
    );
    return PhoneInvitation.fromJson(await _handleMapResponse(response));
  }

  Future<void> cancelPhoneInvitation() async {
    final response = await _adminRequest(
      'DELETE',
      '/api/v1/pairing/invitations',
    );
    await _handleMapResponse(response);
  }

  Future<GpioRelayOptions> fetchRelayOptions() async {
    final response = await _adminRequest('GET', '/api/v1/relays/options');
    return GpioRelayOptions.fromJson(await _handleMapResponse(response));
  }

  Future<void> addGpioRelay(GpioRelayDraft relay) async {
    final response = await _adminRequest(
      'POST',
      '/api/v1/relays',
      relay.toJson(),
    );
    await _handleMapResponse(response);
  }

  Future<void> forgetPhone(String id) async {
    final response = await _adminRequest(
      'DELETE',
      '/api/v1/pairing/devices/${Uri.encodeComponent(id)}',
    );
    await _handleMapResponse(response);
  }

  Future<DvrAdminConfig> fetchDvrConfig() async {
    final response = await _adminRequest('GET', '/api/v1/dvr/config');
    return DvrAdminConfig.fromJson(await _handleMapResponse(response));
  }

  Future<DvrAdminConfig> saveDvrOptions(
    DvrOptions options,
    DvrOptions original,
  ) async {
    final changes = options.toJson(original: original);
    if (changes.isEmpty) return fetchDvrConfig();
    final response = await _adminRequest(
      'PATCH',
      '/api/v1/dvr/config',
      changes,
    );
    return DvrAdminConfig.fromJson(await _handleMapResponse(response));
  }

  Future<DvrAdminConfig> saveDvrCamera(DvrCameraOptions options) async {
    final response = await _adminRequest(
      'PATCH',
      '/api/v1/dvr/channels/${options.index}',
      options.toJson(),
    );
    return DvrAdminConfig.fromJson(await _handleMapResponse(response));
  }

  Future<bool> testDvrVoice(int? channel) async {
    final response = await _adminRequest('POST', '/api/v1/dvr/test-voice', {
      'channel': channel,
    });
    return (await _handleMapResponse(response))['played'] == true;
  }

  Future<void> triggerDvrAlarm(int channel) async {
    final response = await _adminRequest(
      'POST',
      '/api/v1/dvr/channels/$channel/trigger-alarm',
    );
    await _handleMapResponse(response);
  }

  /// Opens a WebSocket stream through Cloudflare Zero Trust Access using
  /// CF-Access-Client-Id, CF-Access-Client-Secret, and X-API-Key headers.
  WebSocketChannel connectWebSocket() {
    return IOWebSocketChannel.connect(
      config.wsUri,
      headers: config.buildHeaders(jsonContent: false),
      pingInterval: const Duration(seconds: 25),
      customClient: _pairedIo,
    );
  }

  void close() {
    _http.close();
    _pairedIo?.close(force: true);
  }
}
