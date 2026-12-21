import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/api_client.dart';
import '../core/config_storage.dart';
import '../models/controller_admin_models.dart';
import '../models/pairing_link.dart';
import '../models/sensor_management.dart';
import '../models/system_models.dart';
import 'notification_service.dart';

enum ConnectionStatus {
  unconfigured,
  connecting,
  connected,
  reconnecting,
  error,
}

class SystemController extends ChangeNotifier {
  SystemController({PiApiClient Function(ConnectionConfig)? createApi})
    : _createApi = createApi ?? PiApiClient.new;

  final PiApiClient Function(ConnectionConfig) _createApi;
  final ConfigStorage _storage = ConfigStorage();
  final ValueNotifier<String?> language = ValueNotifier(
    ConfigStorage.defaultLanguage,
  );

  ConnectionConfig _config = const ConnectionConfig(
    baseUrl: '',
    apiKey: '',
    cfAccessClientId: '',
    cfAccessClientSecret: '',
    defaultSnoozeMinutes: 5,
    deviceName: 'Father Mobile',
  );

  PiApiClient? _api;
  WebSocketChannel? _ws;
  StreamSubscription? _wsSub;
  StreamSubscription<String>? _tokenRefreshSub;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;

  ConnectionStatus _connectionStatus = ConnectionStatus.unconfigured;
  String? _lastError;
  bool _busy = false;
  SystemSnapshot? _snapshot;
  PhoneAccess? _pairedAccess;

  ConnectionConfig get config => _config;
  ConnectionStatus get connectionStatus => _connectionStatus;
  String? get lastError => _lastError;
  bool get isBusy => _busy;
  SystemSnapshot? get snapshot => _snapshot;
  PhoneAccess get phoneAccess =>
      _pairedAccess ??
      (_config.isPaired && _snapshot == null
          ? PhoneAccess.viewOnly
          : PhoneAccess.full);
  bool get canManagePairedPhones =>
      config.isPaired && phoneAccess.role == 'full';
  bool get canManageDvr => config.isConfigured && phoneAccess.role == 'full';
  bool get canAddRelay => config.isConfigured && phoneAccess.role == 'full';

  PiApiClient _requireAdminApi(bool allowed) {
    if (!allowed) {
      throw const ApiException(
        'This action requires Full access.',
        statusCode: 403,
      );
    }
    final api = _api;
    if (api == null || _connectionStatus != ConnectionStatus.connected) {
      throw const ApiException('Controller is offline');
    }
    return api;
  }

  Future<List<PairedPhone>> fetchPairedPhones() =>
      _requireAdminApi(canManagePairedPhones).fetchPairedPhones();

  Future<PairedPhone> savePhoneGrant(String id, PhoneGrant grant) =>
      _requireAdminApi(canManagePairedPhones).savePhoneGrant(id, grant);

  Future<void> forgetPhone(String id) =>
      _requireAdminApi(canManagePairedPhones).forgetPhone(id);

  Future<PhoneInvitation> invitePhone(String label) =>
      _requireAdminApi(canManagePairedPhones).invitePhone(label);

  Future<void> cancelPhoneInvitation() =>
      _requireAdminApi(canManagePairedPhones).cancelPhoneInvitation();

  Future<GpioRelayOptions> fetchRelayOptions() =>
      _requireAdminApi(canAddRelay).fetchRelayOptions();

  Future<void> addGpioRelay(GpioRelayDraft draft) async {
    final api = _requireAdminApi(canAddRelay);
    await api.addGpioRelay(draft);
    await _refreshSnapshot(reportError: false);
  }

  Future<DvrAdminConfig> fetchDvrConfig() =>
      _requireAdminApi(canManageDvr).fetchDvrConfig();

  Future<DvrAdminConfig> saveDvrOptions(
    DvrOptions options,
    DvrOptions original,
  ) => _requireAdminApi(canManageDvr).saveDvrOptions(options, original);

  Future<DvrAdminConfig> saveDvrCamera(DvrCameraOptions options) =>
      _requireAdminApi(canManageDvr).saveDvrCamera(options);

  Future<bool> testDvrVoice(int? channel) =>
      _requireAdminApi(canManageDvr).testDvrVoice(channel);

  Future<void> triggerDvrAlarm(int channel) =>
      _requireAdminApi(canManageDvr).triggerDvrAlarm(channel);

  List<RelayItem> get relays => _snapshot?.relays ?? const [];
  List<SensorItem> get sensors => _snapshot?.sensors ?? const [];
  AlarmStatus get alarm => _snapshot?.alarm ?? const AlarmStatus.idle();
  AuxAlarmStatus get auxAlarm =>
      _snapshot?.auxAlarm ?? const AuxAlarmStatus.initial();
  List<SystemEventItem> get events => _snapshot?.recentEvents ?? const [];
  bool get isMockMode => _snapshot?.isMockMode ?? false;

  Future<void> init() async {
    _config = await _storage.load();
    language.value = await _storage.loadLanguage();

    NotificationService.onForegroundAction = (actionId) {
      if (actionId == kActionSnooze) {
        snoozeAlarm();
      } else if (actionId == kActionDismiss) {
        dismissAlarm();
      }
    };

    NotificationService.onAlarmPushReceived = (_) {
      refresh();
    };

    _tokenRefreshSub = NotificationService.onTokenRefresh?.listen((token) {
      _registerFcmToken(token);
    });

    if (_config.isConfigured) {
      await connect();
    } else {
      _connectionStatus = ConnectionStatus.unconfigured;
      notifyListeners();
    }
  }

  Future<void> updateLanguage(String? value) async {
    await _storage.saveLanguage(value);
    language.value = value;
  }

  Future<void> updateConfig(ConnectionConfig newConfig) async {
    await _storage.save(newConfig);
    _config = newConfig;
    _snapshot = null;
    _pairedAccess = null;
    await disconnect();
    if (_config.isConfigured) {
      await connect();
    } else {
      _connectionStatus = ConnectionStatus.unconfigured;
      notifyListeners();
    }
  }

  Future<ConnectionConfig> loadManualConnection() => _storage.loadManual();

  Future<void> pairWithController(PairingLink link) async {
    final pairing = await PiApiClient.redeemPairing(link);
    final candidate = ConnectionConfig(
      baseUrl: link.controller.toString(),
      apiKey: pairing.token,
      cfAccessClientId: '',
      cfAccessClientSecret: '',
      localCertificate: link.certificate,
      remotePairing: pairing.remote,
      defaultSnoozeMinutes: _config.defaultSnoozeMinutes,
      deviceName: _config.deviceName,
    );
    await updateConfig(candidate);
  }

  Future<SystemSnapshot> _connectSnapshot() async {
    _api = _createApi(_config);
    try {
      return await _api!.fetchSnapshot();
    } on Exception catch (error) {
      if (_config.remotePairing == null ||
          (error is! SocketException && error is! TimeoutException)) {
        rethrow;
      }
      _api?.close();
      _api = _createApi(_config.forLocalPairing());
      return _api!.fetchSnapshot();
    }
  }

  Future<void> connect() async {
    _reconnectTimer?.cancel();
    _api?.close();
    _connectionStatus = ConnectionStatus.connecting;
    _lastError = null;
    notifyListeners();

    try {
      final snap = await _connectSnapshot();
      _applySnapshot(snap, fromPushEvent: false);
      _connectionStatus = ConnectionStatus.connected;
      _reconnectAttempts = 0;
      notifyListeners();

      _openWebSocket();
      unawaited(registerCurrentFcmToken());
    } catch (e) {
      _lastError =
          !_config.isPaired
              ? e.toString()
              : switch (e) {
                TlsException() || ApiException(statusCode: 401) =>
                  'This connection needs a new setup QR.',
                ApiException(statusCode: 403) ||
                ApiException(statusCode: 302) =>
                  'Cloudflare could not authenticate this connection. Scan a new setup QR on the home network.',
                SocketException() || TimeoutException() =>
                  _config.remotePairing == null
                      ? 'Controller unreachable. Join its network or use Manual connection for remote access.'
                      : 'Controller unreachable. Check your internet or join its home network.',
                _ => e.toString(),
              };
      _connectionStatus = ConnectionStatus.error;
      notifyListeners();
      if (!_config.isPaired || e is! ApiException || e.statusCode != 401) {
        _scheduleReconnect();
      }
    }
  }

  void _openWebSocket() {
    _wsSub?.cancel();
    try {
      _ws?.sink.close();
    } catch (_) {}

    if (_api == null) return;
    try {
      _ws = _api!.connectWebSocket();
      _wsSub = _ws!.stream.listen(
        (dynamic raw) {
          _handleWsMessage(raw);
        },
        onError: (Object err) {
          _lastError = err.toString();
          _connectionStatus = ConnectionStatus.reconnecting;
          notifyListeners();
          _scheduleReconnect();
        },
        onDone: () {
          if (_config.isConfigured) {
            _connectionStatus = ConnectionStatus.reconnecting;
            notifyListeners();
            _scheduleReconnect();
          }
        },
      );
    } catch (e) {
      _lastError = e.toString();
      _connectionStatus = ConnectionStatus.reconnecting;
      notifyListeners();
      _scheduleReconnect();
    }
  }

  void _handleWsMessage(dynamic raw) {
    try {
      final decoded = jsonDecode(raw.toString()) as Map<String, dynamic>;
      final type = decoded['type'] as String? ?? '';
      final data = decoded['data'];
      if (data is Map<String, dynamic> &&
          (type == 'snapshot' ||
              type == 'state_update' ||
              type == 'relay_updated' ||
              type == 'sensor_updated' ||
              type == 'alarm_triggered' ||
              type == 'alarm_snoozed' ||
              type == 'alarm_dismissed')) {
        final snap = SystemSnapshot.fromJson(data);
        _connectionStatus = ConnectionStatus.connected;
        _lastError = null;
        _reconnectAttempts = 0;
        _applySnapshot(snap, fromPushEvent: type == 'alarm_triggered');
        notifyListeners();
      }
    } catch (_) {}
  }

  void _applySnapshot(SystemSnapshot snap, {required bool fromPushEvent}) {
    final prevPhase = _snapshot?.alarm.phase;
    _snapshot = snap;
    if (snap.pairedAccess != null) _pairedAccess = snap.pairedAccess;

    if (snap.alarm.phase == AlarmPhase.triggered &&
        (prevPhase != AlarmPhase.triggered || fromPushEvent)) {
      NotificationService.showAlarmNotification(
        title: 'ALARM TRIGGERED',
        body: snap.alarm.message,
        relayId: snap.alarm.alarmRelayId,
        snoozeMinutes: _config.defaultSnoozeMinutes,
      );
    } else if (snap.alarm.phase == AlarmPhase.idle &&
        prevPhase != null &&
        prevPhase != AlarmPhase.idle) {
      NotificationService.cancelAlarmNotification();
    }
  }

  void _scheduleReconnect() {
    if (!_config.isConfigured) return;
    _reconnectTimer?.cancel();
    _reconnectAttempts = (_reconnectAttempts + 1).clamp(1, 6);
    final delaySeconds = (2 * _reconnectAttempts).clamp(2, 20);
    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () {
      connect();
    });
  }

  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _ws?.sink.close();
    } catch (_) {}
    _ws = null;
    _api?.close();
    _api = null;
  }

  Future<void> _registerFcmToken(String token) async {
    if (_api == null) return;
    try {
      await _api!.registerFcmToken(token);
    } on ApiException catch (error) {
      debugPrint('Push token registration returned HTTP ${error.statusCode}.');
    } on Exception catch (error) {
      debugPrint('Push token registration failed: ${error.runtimeType}.');
    }
  }

  Future<void> registerCurrentFcmToken() async {
    final connection = _api;
    if (connection == null) return;
    final token = await NotificationService.getFcmToken();
    if (token != null && identical(connection, _api)) {
      await _registerFcmToken(token);
    }
  }

  Future<void> refresh() => _refreshSnapshot();

  Future<void> _refreshSnapshot({bool reportError = true}) async {
    if (_api == null) return;
    try {
      final snap = await _api!.fetchSnapshot();
      _applySnapshot(snap, fromPushEvent: false);
      _connectionStatus = ConnectionStatus.connected;
      _lastError = null;
      notifyListeners();
    } catch (e) {
      if (reportError) {
        _lastError = e.toString();
        notifyListeners();
      }
    }
  }

  Future<bool> testConnection(ConnectionConfig candidate) async {
    final tempApi = PiApiClient(candidate);
    try {
      await tempApi.fetchSnapshot();
      return true;
    } finally {
      tempApi.close();
    }
  }

  Future<void> _runAction(Future<void> Function(PiApiClient api) action) async {
    if (_api == null) return;
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      await action(_api!);
      await refresh();
    } catch (e) {
      _lastError = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> toggleRelay(RelayItem relay) async {
    await _runAction((api) => api.setRelay(relay.id, !relay.isOn));
  }

  Future<void> renameRelay(int relayId, String newName) async {
    await _runAction((api) => api.renameRelay(relayId, newName));
  }

  Future<void> triggerManualAlarm({
    String message = 'Manual alarm triggered',
  }) async {
    await _runAction(
      (api) => api.triggerAlarm(source: _config.deviceName, message: message),
    );
  }

  Future<void> snoozeAlarm({int? minutes}) async {
    if (!phoneAccess.canControlAlarm) return;
    final snoozeMin = minutes ?? _config.defaultSnoozeMinutes;
    await _runAction((api) async {
      await api.snoozeAlarm(minutes: snoozeMin);
      await NotificationService.showSnoozedNotification(
        null,
        minutes: snoozeMin,
      );
    });
  }

  Future<void> dismissAlarm() async {
    if (!phoneAccess.canControlAlarm) return;
    await _runAction((api) async {
      await api.dismissAlarm();
      await NotificationService.cancelAlarmNotification();
    });
  }

  Future<void> setSensorArmed(SensorItem sensor, bool armed) async {
    await _runAction((api) => api.updateSensor(sensor.id, armed: armed));
  }

  Future<SensorManagementOptions> fetchSensorOptions() async {
    final api = _api;
    if (api == null) throw const ApiException('Controller is offline');
    return api.fetchSensorOptions();
  }

  Future<void> addSensor(SensorInputConfig sensor) =>
      _runSensorMutation((api) => api.addSensor(sensor));

  Future<void> removeSensor(SensorItem sensor) =>
      _runSensorMutation((api) => api.removeSensor(sensor.id));

  Future<void> _runSensorMutation(
    Future<void> Function(PiApiClient api) action,
  ) async {
    final api = _api;
    if (api == null) throw const ApiException('Controller is offline');
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      try {
        await action(api);
      } on TimeoutException {
        await _refreshSnapshot(reportError: false);
        rethrow;
      }
      await _refreshSnapshot(reportError: false);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> setAuxAlarmEnabled(bool enabled) async {
    await _runAction((api) => api.updateAuxAlarm(enabled: enabled));
  }

  Future<void> setAuxAlarmVolume(int volumePercent) async {
    await _runAction((api) => api.updateAuxAlarm(volumePercent: volumePercent));
  }

  Future<void> testAuxAlarm() async {
    await _runAction((api) => api.testAuxAlarm());
  }

  Future<void> simulateSensorTrigger(SensorItem sensor, bool triggered) async {
    await _runAction((api) => api.simulateSensor(sensor.id, triggered));
  }

  @override
  void dispose() {
    language.dispose();
    _tokenRefreshSub?.cancel();
    disconnect();
    super.dispose();
  }
}
