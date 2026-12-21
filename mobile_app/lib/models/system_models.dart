enum AlarmPhase {
  idle,
  triggered,
  snoozed;

  static AlarmPhase fromString(String value) {
    switch (value.toLowerCase()) {
      case 'triggered':
        return AlarmPhase.triggered;
      case 'snoozed':
        return AlarmPhase.snoozed;
      default:
        return AlarmPhase.idle;
    }
  }
}

class RelayItem {
  final int id;
  final String name;
  final int pin;
  final bool activeLow;
  final bool isAlarmRelay;
  final bool isOn;
  final DateTime updatedAt;

  const RelayItem({
    required this.id,
    required this.name,
    required this.pin,
    required this.activeLow,
    required this.isAlarmRelay,
    required this.isOn,
    required this.updatedAt,
  });

  factory RelayItem.fromJson(Map<String, dynamic> json) {
    return RelayItem(
      id: json['id'] as int,
      name: json['name'] as String,
      pin: json['pin'] as int,
      activeLow: json['active_low'] as bool? ?? true,
      isAlarmRelay: json['is_alarm_relay'] as bool? ?? false,
      isOn: json['is_on'] as bool? ?? false,
      updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}

class SensorItem {
  final String id;
  final String name;
  final String sensorType;
  final int pin;
  final bool armed;
  final bool triggersAlarm;
  final bool triggered;
  final DateTime? lastTriggeredAt;

  const SensorItem({
    required this.id,
    required this.name,
    required this.sensorType,
    required this.pin,
    required this.armed,
    required this.triggersAlarm,
    required this.triggered,
    this.lastTriggeredAt,
  });

  factory SensorItem.fromJson(Map<String, dynamic> json) {
    return SensorItem(
      id: json['id'] as String,
      name: json['name'] as String,
      sensorType: json['sensor_type'] as String? ?? 'generic',
      pin: json['pin'] as int,
      armed: json['armed'] as bool? ?? false,
      triggersAlarm: json['triggers_alarm'] as bool? ?? true,
      triggered: json['triggered'] as bool? ?? false,
      lastTriggeredAt: json['last_triggered_at'] != null
          ? DateTime.tryParse(json['last_triggered_at'] as String)
          : null,
    );
  }
}

class AlarmStatus {
  final AlarmPhase phase;
  final int alarmRelayId;
  final String? source;
  final String? message;
  final String mode;
  final double delaySeconds;
  final double onSeconds;
  final double offSeconds;
  final int repeatCount;
  final double stopAfterSeconds;
  final DateTime? triggeredAt;
  final DateTime? snoozedUntil;
  final int snoozeCount;
  final int defaultSnoozeMinutes;

  const AlarmStatus({
    required this.phase,
    required this.alarmRelayId,
    this.source,
    this.message,
    this.mode = 'continuous',
    this.delaySeconds = 0,
    this.onSeconds = 5,
    this.offSeconds = 3,
    this.repeatCount = 0,
    this.stopAfterSeconds = 0,
    this.triggeredAt,
    this.snoozedUntil,
    required this.snoozeCount,
    required this.defaultSnoozeMinutes,
  });

  const AlarmStatus.idle()
      : phase = AlarmPhase.idle,
        alarmRelayId = 4,
        source = null,
        message = null,
        mode = 'continuous',
        delaySeconds = 0,
        onSeconds = 5,
        offSeconds = 3,
        repeatCount = 0,
        stopAfterSeconds = 0,
        triggeredAt = null,
        snoozedUntil = null,
        snoozeCount = 0,
        defaultSnoozeMinutes = 5;

  bool get isTriggered => phase == AlarmPhase.triggered;
  bool get isSnoozed => phase == AlarmPhase.snoozed;
  bool get isActive => phase != AlarmPhase.idle;

  String get patternSummary {
    final pat = mode == 'pulse'
        ? 'Pulse ${onSeconds.toStringAsFixed(0)}s/${offSeconds.toStringAsFixed(0)}s ×${repeatCount == 0 ? "∞" : repeatCount}'
        : 'Continuous';
    final stop = stopAfterSeconds > 0
        ? 'Auto-stop ${stopAfterSeconds.toStringAsFixed(0)}s'
        : 'Until Snooze/Stop';
    return '$pat • $stop';
  }

  factory AlarmStatus.fromJson(Map<String, dynamic> json) {
    return AlarmStatus(
      phase: AlarmPhase.fromString(json['phase'] as String? ?? 'idle'),
      alarmRelayId: json['alarm_relay_id'] as int? ?? 4,
      source: json['source'] as String?,
      message: json['message'] as String?,
      mode: json['mode'] as String? ?? 'continuous',
      delaySeconds: (json['delay_seconds'] as num?)?.toDouble() ?? 0,
      onSeconds: (json['on_seconds'] as num?)?.toDouble() ?? 5,
      offSeconds: (json['off_seconds'] as num?)?.toDouble() ?? 3,
      repeatCount: json['repeat_count'] as int? ?? 0,
      stopAfterSeconds: (json['stop_after_seconds'] as num?)?.toDouble() ?? 0,
      triggeredAt: json['triggered_at'] != null
          ? DateTime.tryParse(json['triggered_at'] as String)
          : null,
      snoozedUntil: json['snoozed_until'] != null
          ? DateTime.tryParse(json['snoozed_until'] as String)
          : null,
      snoozeCount: json['snooze_count'] as int? ?? 0,
      defaultSnoozeMinutes: json['default_snooze_minutes'] as int? ?? 5,
    );
  }
}

class SystemEventItem {
  final int id;
  final String category;
  final String action;
  final String details;
  final DateTime createdAt;

  const SystemEventItem({
    required this.id,
    required this.category,
    required this.action,
    required this.details,
    required this.createdAt,
  });

  factory SystemEventItem.fromJson(Map<String, dynamic> json) {
    return SystemEventItem(
      id: json['id'] as int,
      category: json['category'] as String? ?? 'system',
      action: json['action'] as String? ?? '',
      details: json['details'] as String? ?? '',
      createdAt: DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}

class AuxAlarmStatus {
  final bool enabled;
  final bool isPlaying;
  final int volumePercent;
  final String audioDevice;
  final String soundFile;
  final bool playerAvailable;

  const AuxAlarmStatus({
    required this.enabled,
    required this.isPlaying,
    required this.volumePercent,
    required this.audioDevice,
    required this.soundFile,
    required this.playerAvailable,
  });

  const AuxAlarmStatus.initial()
      : enabled = true,
        isPlaying = false,
        volumePercent = 90,
        audioDevice = 'default',
        soundFile = 'alarm_siren.wav',
        playerAvailable = true;

  factory AuxAlarmStatus.fromJson(Map<String, dynamic> json) {
    return AuxAlarmStatus(
      enabled: json['enabled'] as bool? ?? true,
      isPlaying: json['is_playing'] as bool? ?? false,
      volumePercent: json['volume_percent'] as int? ?? 90,
      audioDevice: json['audio_device'] as String? ?? 'default',
      soundFile: json['sound_file'] as String? ?? 'alarm_siren.wav',
      playerAvailable: json['player_available'] as bool? ?? false,
    );
  }
}

class PhoneAccess {
  const PhoneAccess(this.role, {this.relayIds = const {}, this.sensorIds = const {}});

  static const full = PhoneAccess('full');
  static const viewOnly = PhoneAccess('view_only');

  final String role;
  final Set<int> relayIds;
  final Set<String> sensorIds;

  bool get canControlAlarm => role == 'full';
  bool get canChangeSettings => role == 'full' || role == 'settings';
  bool get canArmSensors => canChangeSettings || sensorIds.isNotEmpty;
  bool canControlRelay(int id) => role == 'full' ||
      (role == 'selected' && relayIds.contains(id));
  bool canArmSensor(String id) => canChangeSettings ||
      (role == 'selected' && sensorIds.contains(id));

  String get label => switch (role) {
    'full' => 'Full access',
    'settings' => 'Settings access',
    'selected' => 'Selected devices',
    _ => 'View only',
  };

  factory PhoneAccess.fromJson(Map<String, dynamic> json) {
    final role = json['role'];
    if (role == 'full') return full;
    if (role == 'settings') return const PhoneAccess('settings');
    if (role != 'selected') return viewOnly;
    final relays = json['relay_ids'];
    final sensors = json['sensor_ids'];
    return PhoneAccess(
      'selected',
      relayIds: relays is List ? relays.whereType<int>().toSet() : const {},
      sensorIds: sensors is List ? sensors.whereType<String>().toSet() : const {},
    );
  }
}

class SystemSnapshot {
  final String version;
  final String hardwareDriver;
  final DateTime serverTime;
  final List<RelayItem> relays;
  final List<SensorItem> sensors;
  final AlarmStatus alarm;
  final AuxAlarmStatus auxAlarm;
  final List<SystemEventItem> recentEvents;
  final PhoneAccess? pairedAccess;

  const SystemSnapshot({
    this.version = '1.0.0',
    required this.hardwareDriver,
    required this.serverTime,
    required this.relays,
    required this.sensors,
    required this.alarm,
    required this.auxAlarm,
    required this.recentEvents,
    this.pairedAccess,
  });

  bool get isMockMode => hardwareDriver == 'mock_gpio';

  factory SystemSnapshot.fromJson(Map<String, dynamic> json) {
    return SystemSnapshot(
      version: json['version'] as String? ?? '1.0.0',
      hardwareDriver: json['hardware_driver'] as String? ?? 'unknown',
      serverTime: DateTime.tryParse(json['server_time'] as String? ?? '') ??
          DateTime.now(),
      relays: (json['relays'] as List<dynamic>? ?? const [])
          .map((e) => RelayItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      sensors: (json['sensors'] as List<dynamic>? ?? const [])
          .map((e) => SensorItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      alarm: json['alarm'] != null
          ? AlarmStatus.fromJson(json['alarm'] as Map<String, dynamic>)
          : const AlarmStatus.idle(),
      auxAlarm: json['aux_alarm'] != null
          ? AuxAlarmStatus.fromJson(json['aux_alarm'] as Map<String, dynamic>)
          : const AuxAlarmStatus.initial(),
      recentEvents: (json['recent_events'] as List<dynamic>? ?? const [])
          .map((e) => SystemEventItem.fromJson(e as Map<String, dynamic>))
          .toList(),
      pairedAccess: switch (json['paired_access']) {
        final Map<String, dynamic> access => PhoneAccess.fromJson(access),
        _ => null,
      },
    );
  }
}
