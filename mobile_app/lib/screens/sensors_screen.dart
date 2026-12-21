import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/app_strings.dart';
import '../core/theme.dart';
import '../models/system_models.dart';
import '../services/system_controller.dart';
import 'gpio_board_screen.dart';
import 'sensor_editor_dialog.dart';

class SensorsScreen extends StatelessWidget {
  final SystemController controller;

  const SensorsScreen({super.key, required this.controller});

  IconData _iconForType(String type) {
    switch (type) {
      case 'door':
        return Icons.sensor_door_rounded;
      case 'motion':
        return Icons.directions_run_rounded;
      case 'smoke_gas':
        return Icons.local_fire_department_rounded;
      default:
        return Icons.sensors_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final sensors = controller.sensors;
    final connected = controller.connectionStatus == ConnectionStatus.connected;
    return RefreshIndicator(
      onRefresh: controller.refresh,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppTheme.accentCyan.withOpacity(0.1),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppTheme.accentCyan.withOpacity(0.35)),
            ),
            child: Row(
              children: [
                const Icon(Icons.memory_rounded, color: AppTheme.accentCyan),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.tr(
                        controller.phoneAccess.canArmSensors
                            ? 'Arm a connected sensor to let it trigger the alarm.'
                            : 'View sensor status and recent triggers.'),
                    style: TextStyle(color: Colors.white70, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 4,
            children: [
              OutlinedButton.icon(
                onPressed:
                    () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const GpioBoardScreen(),
                      ),
                    ),
                icon: const Icon(Icons.memory_rounded),
                label: Text(context.tr('GPIO board')),
              ),
              if (connected && controller.phoneAccess.canChangeSettings)
                FilledButton.icon(
                  onPressed:
                      controller.isBusy
                          ? null
                          : () => showDialog<void>(
                            context: context,
                            builder:
                                (_) =>
                                    SensorEditorDialog(controller: controller),
                          ),
                  icon: const Icon(Icons.add),
                  label: Text(context.tr('Add sensor')),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (sensors.isEmpty)
            Padding(
              padding: EdgeInsets.only(top: 40),
              child: Center(
                child: Text(
                  context.tr(connected
                      ? 'No sensors configured.'
                      : 'Connect to the controller to load sensors'),
                  style: TextStyle(color: Colors.white54),
                ),
              ),
            )
          else
            ...sensors
                .map((sensor) => _buildSensorCard(context, sensor, connected)),
        ],
      ),
    );
  }

  Widget _buildSensorCard(
      BuildContext context, SensorItem sensor, bool connected) {
    final isAlert = sensor.triggered;
    final lastStr = sensor.lastTriggeredAt != null
        ? DateFormat('MMM d, HH:mm:ss', context.appStrings.languageCode)
            .format(sensor.lastTriggeredAt!.toLocal())
        : context.tr('Never triggered');

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (isAlert ? AppTheme.alarmRed : AppTheme.accentCyan)
                        .withOpacity(0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    _iconForType(sensor.sensorType),
                    color: isAlert ? AppTheme.alarmRed : AppTheme.accentCyan,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.appStrings.deviceLabel(sensor.name),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'BCM ${sensor.pin} • ${context.tr(isAlert ? "TRIGGERED" : "Normal")} • $lastStr',
                        style: TextStyle(
                          color: isAlert ? AppTheme.alarmRed : Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  children: [
                    Switch(
                      value: sensor.armed,
                      onChanged: controller.phoneAccess.canArmSensor(sensor.id)
                          ? (val) => controller.setSensorArmed(sensor, val)
                          : null,
                      activeColor: AppTheme.activeGreen,
                    ),
                    Text(
                      sensor.armed
                          ? context.tr('Armed')
                          : context.tr('Disarmed'),
                      style: TextStyle(
                        fontSize: 10.5,
                        color: sensor.armed
                            ? AppTheme.activeGreen
                            : Colors.white38,
                      ),
                    ),
                  ],
                ),
                if (connected && controller.phoneAccess.canChangeSettings)
                  PopupMenuButton<String>(
                    tooltip: context.tr('Manage {0}', [
                      context.appStrings.deviceLabel(sensor.name),
                    ]),
                    enabled: !controller.isBusy,
                    onSelected: (_) => _confirmRemoval(context, sensor),
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        value: 'remove',
                        child: Text(context.tr('Remove sensor')),
                      ),
                    ],
                  ),
              ],
            ),
            if (controller.isMockMode && controller.phoneAccess.canControlAlarm) ...[
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: OutlinedButton.icon(
                  onPressed: () => controller.simulateSensorTrigger(
                      sensor, !sensor.triggered),
                  icon: Icon(
                    sensor.triggered
                        ? Icons.restart_alt_rounded
                        : Icons.bolt_rounded,
                    size: 16,
                  ),
                  label: Text(
                    sensor.triggered
                        ? context.tr('Reset Mock Sensor')
                        : context.tr('Simulate Sensor Trigger'),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmRemoval(BuildContext context, SensorItem sensor) async {
    final name = context.appStrings.deviceLabel(sensor.name);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Remove {0}?', [name])),
        content: Text(context.tr(
            'The controller will stop monitoring this input. Its past activity stays in the log.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.tr('Remove sensor')),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await controller.removeSensor(sensor);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            sensorManagementError(context, error, 'Could not remove sensor.')),
      ));
    }
  }
}
