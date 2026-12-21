import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class RemotePairingConfig {
  final String origin;
  final String clientId;
  final String clientSecret;

  const RemotePairingConfig._(this.origin, this.clientId, this.clientSecret);

  factory RemotePairingConfig.fromJson(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Invalid remote pairing settings');
    }
    final origin = value['origin'];
    final clientId = value['cf_access_client_id'];
    final clientSecret = value['cf_access_client_secret'];
    final uri = origin is String ? Uri.tryParse(origin) : null;
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.host.contains('.') ||
        origin != 'https://${uri.host}' ||
        clientId is! String ||
        clientSecret is! String ||
        clientId.trim().isEmpty ||
        clientSecret.trim().isEmpty) {
      throw const FormatException('Invalid remote pairing settings');
    }
    return RemotePairingConfig._(origin as String, clientId, clientSecret);
  }

  static RemotePairingConfig? readOptional(Object? value) {
    if (value == null) return null;
    try {
      return RemotePairingConfig.fromJson(value);
    } on FormatException {
      debugPrint('Invalid Cloudflare pairing settings. Keeping local pairing.');
      return null;
    }
  }

  Map<String, String> toJson() => {
    'origin': origin,
    'cf_access_client_id': clientId,
    'cf_access_client_secret': clientSecret,
  };
}

class ConnectionConfig {
  final String baseUrl;
  final String apiKey;
  final String cfAccessClientId;
  final String cfAccessClientSecret;
  final int defaultSnoozeMinutes;
  final String deviceName;
  final String? localCertificate;
  final RemotePairingConfig? remotePairing;

  const ConnectionConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.cfAccessClientId,
    required this.cfAccessClientSecret,
    required this.defaultSnoozeMinutes,
    required this.deviceName,
    this.localCertificate,
    this.remotePairing,
  });

  bool get isPaired => localCertificate != null;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  String get normalizedBaseUrl {
    final trimmed = remotePairing?.origin ?? baseUrl.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  Uri get wsUri {
    final httpUri = Uri.parse(normalizedBaseUrl);
    final scheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(scheme: scheme, path: '/ws');
  }

  Map<String, String> buildHeaders({bool jsonContent = true}) {
    final headers = <String, String>{'X-API-Key': apiKey.trim()};
    if (jsonContent) {
      headers['Content-Type'] = 'application/json';
    }
    final remote = remotePairing;
    if (remote != null) {
      headers['CF-Access-Client-Id'] = remote.clientId;
      headers['CF-Access-Client-Secret'] = remote.clientSecret;
    } else if (!isPaired &&
        cfAccessClientId.trim().isNotEmpty &&
        cfAccessClientSecret.trim().isNotEmpty) {
      headers['CF-Access-Client-Id'] = cfAccessClientId.trim();
      headers['CF-Access-Client-Secret'] = cfAccessClientSecret.trim();
    }
    return headers;
  }

  ConnectionConfig copyWith({
    String? baseUrl,
    String? apiKey,
    String? cfAccessClientId,
    String? cfAccessClientSecret,
    int? defaultSnoozeMinutes,
    String? deviceName,
  }) {
    return ConnectionConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      apiKey: apiKey ?? this.apiKey,
      cfAccessClientId: cfAccessClientId ?? this.cfAccessClientId,
      cfAccessClientSecret: cfAccessClientSecret ?? this.cfAccessClientSecret,
      defaultSnoozeMinutes: defaultSnoozeMinutes ?? this.defaultSnoozeMinutes,
      deviceName: deviceName ?? this.deviceName,
      localCertificate: localCertificate,
      remotePairing: remotePairing,
    );
  }

  ConnectionConfig forLocalPairing() => ConnectionConfig(
    baseUrl: baseUrl,
    apiKey: apiKey,
    cfAccessClientId: '',
    cfAccessClientSecret: '',
    defaultSnoozeMinutes: defaultSnoozeMinutes,
    deviceName: deviceName,
    localCertificate: localCertificate,
  );
}

class ConfigStorage {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _kBaseUrl = 'fh_base_url';
  static const _kApiKey = 'fh_api_key';
  static const _kCfClientId = 'fh_cf_client_id';
  static const _kCfClientSecret = 'fh_cf_client_secret';
  static const _kSnoozeMinutes = 'fh_snooze_minutes';
  static const _kDeviceName = 'fh_device_name';
  static const _kLanguage = 'fh_language';
  static const _kPairedController = 'fh_paired_controller';
  static const _systemLanguage = 'system';

  static const defaultLanguage = 'ar';

  Future<String?> loadLanguage() async {
    // An unset or unrecognized preference uses the app default.
    return switch (await _storage.read(key: _kLanguage)) {
      'en' => 'en',
      _systemLanguage => null,
      _ => defaultLanguage,
    };
  }

  Future<void> saveLanguage(String? language) =>
      _storage.write(key: _kLanguage, value: language ?? _systemLanguage);

  Future<ConnectionConfig> load() async {
    final values = await _storage.readAll();
    final manual = _manualConfig(values);
    final paired = values[_kPairedController];
    if (paired == null) return manual;
    try {
      final decoded = jsonDecode(paired);
      if (decoded is Map<String, dynamic> &&
          decoded['origin'] is String &&
          decoded['token'] is String &&
          decoded['certificate'] is String) {
        return ConnectionConfig(
          baseUrl: decoded['origin'] as String,
          apiKey: decoded['token'] as String,
          localCertificate: decoded['certificate'] as String,
          remotePairing: RemotePairingConfig.readOptional(decoded['remote']),
          cfAccessClientId: '',
          cfAccessClientSecret: '',
          defaultSnoozeMinutes: manual.defaultSnoozeMinutes,
          deviceName: manual.deviceName,
        );
      }
    } on FormatException {
      // A damaged profile does not prevent using the saved manual connection.
    }
    return manual;
  }

  Future<ConnectionConfig> loadManual() async =>
      _manualConfig(await _storage.readAll());

  ConnectionConfig _manualConfig(Map<String, String> values) {
    return ConnectionConfig(
      baseUrl: values[_kBaseUrl] ?? '',
      apiKey: values[_kApiKey] ?? '',
      cfAccessClientId: values[_kCfClientId] ?? '',
      cfAccessClientSecret: values[_kCfClientSecret] ?? '',
      defaultSnoozeMinutes: int.tryParse(values[_kSnoozeMinutes] ?? '') ?? 5,
      deviceName: values[_kDeviceName] ?? 'Father Mobile',
    );
  }

  Future<void> save(ConnectionConfig config) async {
    await Future.wait([
      _storage.write(
        key: _kSnoozeMinutes,
        value: config.defaultSnoozeMinutes.toString(),
      ),
      _storage.write(key: _kDeviceName, value: config.deviceName.trim()),
    ]);
    if (config.isPaired) {
      await _storage.write(
        key: _kPairedController,
        value: jsonEncode({
          'origin': config.baseUrl,
          'token': config.apiKey,
          'certificate': config.localCertificate,
          if (config.remotePairing case final remote?)
            'remote': remote.toJson(),
        }),
      );
      return;
    }
    await Future.wait([
      _storage.write(key: _kBaseUrl, value: config.baseUrl.trim()),
      _storage.write(key: _kApiKey, value: config.apiKey.trim()),
      _storage.write(key: _kCfClientId, value: config.cfAccessClientId.trim()),
      _storage.write(
        key: _kCfClientSecret,
        value: config.cfAccessClientSecret.trim(),
      ),
    ]);
    await _storage.delete(key: _kPairedController);
  }
}
