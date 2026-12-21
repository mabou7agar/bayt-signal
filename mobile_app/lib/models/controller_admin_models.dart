import 'system_models.dart';

class PhoneInvitation {
  const PhoneInvitation(this.setupLink, this.modules, this.validForSeconds);

  final String setupLink;
  final List<String> modules;
  final int validForSeconds;

  factory PhoneInvitation.fromJson(Map<String, dynamic> json) =>
      PhoneInvitation(
        json['setup_link'] as String,
        (json['modules'] as List).cast<String>(),
        json['valid_for_seconds'] as int,
      );
}

class GpioRelayDraft {
  const GpioRelayDraft(this.name, this.pin, this.activeLow);

  final String name;
  final int pin;
  final bool activeLow;

  Map<String, Object> toJson() => {
    'name': name,
    'pin': pin,
    'active_low': activeLow,
  };
}

class GpioRelayOptions {
  const GpioRelayOptions(this.enabled, this.availablePins);

  final bool enabled;
  final List<int> availablePins;

  factory GpioRelayOptions.fromJson(Map<String, dynamic> json) =>
      GpioRelayOptions(
        json['enabled'] as bool,
        (json['available_pins'] as List).cast<int>(),
      );
}

class PairedPhone {
  const PairedPhone({
    required this.id,
    required this.label,
    required this.registeredName,
    required this.access,
    this.isCurrent = false,
  });

  final String id;
  final String label;
  final String? registeredName;
  final PhoneAccess access;
  final bool isCurrent;

  factory PairedPhone.fromJson(
    Map<String, dynamic> json, {
    String? currentId,
  }) => PairedPhone(
    id: json['id'] as String,
    label: json['label'] as String,
    registeredName: json['registered_name'] as String?,
    access: PhoneAccess.fromJson(json['access'] as Map<String, dynamic>),
    isCurrent: currentId == json['id'],
  );
}

class PhoneGrant {
  const PhoneGrant(this.label, this.access);

  final String label;
  final PhoneAccess access;

  Map<String, Object> toJson() => {
    'label': label,
    'access': {
      'role': access.role,
      'relay_ids': access.relayIds.toList(),
      'sensor_ids': access.sensorIds.toList(),
    },
  };
}

class DvrOptions {
  const DvrOptions({
    required this.ip,
    required this.port,
    required this.username,
    required this.cooldown,
    required this.volume,
    required this.voice,
    required this.speed,
    required this.bridgeEnabled,
    this.password,
  });

  final String ip;
  final int port;
  final String username;
  final String? password;
  final double cooldown;
  final int volume;
  final String voice;
  final int speed;
  final bool bridgeEnabled;

  factory DvrOptions.fromJson(Map<String, dynamic> json) => DvrOptions(
    ip: json['ip'] as String,
    port: json['port'] as int,
    username: json['username'] as String,
    cooldown: (json['cooldown_seconds'] as num).toDouble(),
    volume: json['audio_volume_percent'] as int,
    voice: json['tts_voice'] as String,
    speed: json['tts_speed_wpm'] as int,
    bridgeEnabled: json['bridge_enabled'] as bool,
  );

  Map<String, Object?> toJson({DvrOptions? original}) => {
    if (original?.ip != ip) 'ip': ip,
    if (original?.port != port) 'port': port,
    if (original?.username != username) 'username': username,
    if (password case final value? when value.isNotEmpty) 'password': value,
    if (original?.cooldown != cooldown) 'cooldown_seconds': cooldown,
    if (original?.volume != volume) 'audio_volume_percent': volume,
    if (original?.voice != voice) 'tts_voice': voice,
    if (original?.speed != speed) 'tts_speed_wpm': speed,
    if (original?.bridgeEnabled != bridgeEnabled)
      'bridge_enabled': bridgeEnabled,
  };
}

class DvrCameraOptions {
  const DvrCameraOptions({
    required this.index,
    required this.name,
    required this.voiceEnabled,
    required this.phrase,
    required this.triggersAlarm,
    required this.relayId,
    required this.pulse,
    required this.delay,
    required this.pulseOn,
    required this.pulseOff,
    required this.repeats,
    required this.autoStop,
  });

  final int index;
  final String name;
  final bool voiceEnabled;
  final String phrase;
  final bool triggersAlarm;
  final int relayId;
  final bool pulse;
  final double delay;
  final double pulseOn;
  final double pulseOff;
  final int repeats;
  final double autoStop;

  factory DvrCameraOptions.fromJson(Map<String, dynamic> json) =>
      DvrCameraOptions(
        index: json['index'] as int,
        name: json['name'] as String,
        voiceEnabled: json['enabled'] as bool,
        phrase: json['tts_fallback'] as String,
        triggersAlarm: json['triggers_alarm'] as bool,
        relayId: json['alarm_relay_id'] as int,
        pulse: json['alarm_mode'] == 'pulse',
        delay: (json['alarm_delay_seconds'] as num).toDouble(),
        pulseOn: (json['alarm_on_seconds'] as num).toDouble(),
        pulseOff: (json['alarm_off_seconds'] as num).toDouble(),
        repeats: json['alarm_repeat_count'] as int,
        autoStop: (json['alarm_stop_after_seconds'] as num).toDouble(),
      );

  Map<String, Object> toJson() => {
    'name': name,
    'enabled': voiceEnabled,
    'tts_fallback': phrase,
    'triggers_alarm': triggersAlarm,
    'alarm_relay_id': relayId,
    'alarm_mode': pulse ? 'pulse' : 'continuous',
    'alarm_delay_seconds': delay,
    'alarm_on_seconds': pulseOn,
    'alarm_off_seconds': pulseOff,
    'alarm_repeat_count': repeats,
    'alarm_stop_after_seconds': autoStop,
  };
}

class DvrAdminConfig {
  const DvrAdminConfig({
    required this.options,
    required this.cameras,
    required this.hasPassword,
    required this.status,
    this.restartResult,
  });

  final DvrOptions options;
  final List<DvrCameraOptions> cameras;
  final bool hasPassword;
  final String status;
  final String? restartResult;

  bool get applied =>
      restartResult == 'restarted' || restartResult == 'mock_restarted';

  factory DvrAdminConfig.fromJson(Map<String, dynamic> json) => DvrAdminConfig(
    options: DvrOptions.fromJson(json),
    cameras:
        (json['channels'] as List)
            .cast<Map<String, dynamic>>()
            .map(DvrCameraOptions.fromJson)
            .toList(),
    hasPassword: json['has_password'] as bool,
    status: json['service_status'] as String,
    restartResult: json['restart_result'] as String?,
  );
}
