class SensorInputConfig {
  final String name;
  final int pin;
  final String sensorType;
  final bool activeHigh;
  final bool pullUp;

  const SensorInputConfig({
    required this.name,
    required this.pin,
    required this.sensorType,
    required this.activeHigh,
    required this.pullUp,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'pin': pin,
        'sensor_type': sensorType,
        'active_high': activeHigh,
        'pull_up': pullUp,
      };
}

class SensorManagementOptions {
  final bool enabled;
  final List<int> availablePins;

  const SensorManagementOptions({
    required this.enabled,
    required this.availablePins,
  });

  factory SensorManagementOptions.fromJson(Map<String, dynamic> json) =>
      SensorManagementOptions(
        enabled: json['enabled'] as bool,
        availablePins: List<int>.from(json['available_pins'] as List),
      );
}
