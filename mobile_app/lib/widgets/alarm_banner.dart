import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../core/theme.dart';
import '../models/system_models.dart';

class AlarmBanner extends StatefulWidget {
  final AlarmStatus alarm;
  final int defaultSnoozeMinutes;
  final VoidCallback? onSnooze;
  final VoidCallback? onDismiss;
  final VoidCallback? onOpenOverlay;
  final VoidCallback? onManualTrigger;

  const AlarmBanner({
    super.key,
    required this.alarm,
    required this.defaultSnoozeMinutes,
    required this.onSnooze,
    required this.onDismiss,
    required this.onOpenOverlay,
    required this.onManualTrigger,
  });

  @override
  State<AlarmBanner> createState() => _AlarmBannerState();
}

class _AlarmBannerState extends State<AlarmBanner> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.alarm.isSnoozed && mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _formatRemaining(DateTime? target) {
    if (target == null) return '--:--';
    final diff = target.toUtc().difference(DateTime.now().toUtc());
    if (diff.isNegative) return '00:00';
    final mins = diff.inMinutes.toString().padLeft(2, '0');
    final secs = (diff.inSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  @override
  Widget build(BuildContext context) {
    final alarm = widget.alarm;

    if (alarm.isTriggered) {
      return Container(
        decoration: BoxDecoration(
          color: AppTheme.alarmRed.withOpacity(0.18),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppTheme.alarmRed, width: 1.8),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.notifications_active_rounded,
                  color: AppTheme.alarmRed,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr(
                            'ALARM ACTIVE — RELAY {0}', [alarm.alarmRelayId]),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${alarm.message ?? context.tr("Relay energized")} • ${context.appStrings.alarmPattern(alarm)}',
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: widget.onOpenOverlay,
                  icon: const Icon(Icons.open_in_full_rounded,
                      color: Colors.white),
                  tooltip: context.tr('Full Screen Alarm'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: widget.onSnooze,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.snoozeAmber,
                      side: const BorderSide(color: AppTheme.snoozeAmber),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.snooze_rounded),
                    label: Text(context
                        .tr('Snooze {0}m', [widget.defaultSnoozeMinutes])),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: widget.onDismiss,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.alarmRed,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.power_settings_new_rounded),
                    label: Text(context.tr('Close Alarm')),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (alarm.isSnoozed) {
      return Container(
        decoration: BoxDecoration(
          color: AppTheme.snoozeAmber.withOpacity(0.14),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppTheme.snoozeAmber, width: 1.5),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.snooze_rounded,
                  color: AppTheme.snoozeAmber,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr('ALARM SNOOZED  •  {0}',
                            [_formatRemaining(alarm.snoozedUntil)]),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        context.tr(
                            'Relay {0} paused. Will re-trigger automatically unless closed.',
                            [alarm.alarmRelayId]),
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: widget.onSnooze,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.snoozeAmber,
                      side: const BorderSide(color: AppTheme.snoozeAmber),
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.more_time_rounded),
                    label: Text(context
                        .tr('+{0}m Snooze', [widget.defaultSnoozeMinutes])),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: widget.onDismiss,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.activeGreen,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.check_circle_outline_rounded),
                    label: Text(context.tr('Close Alarm')),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    // IDLE state
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceDark,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppTheme.activeGreen.withOpacity(0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.shield_rounded,
              color: AppTheme.activeGreen,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('Alarm Ready (Idle)'),
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  context.tr('Linked to Relay 4 • Tap Test to trigger'),
                  style: TextStyle(color: Colors.white60, fontSize: 12.5),
                ),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: widget.onManualTrigger,
            style: TextButton.styleFrom(
              foregroundColor: AppTheme.alarmRed,
              backgroundColor: AppTheme.alarmRed.withOpacity(0.12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: const Icon(Icons.campaign_rounded, size: 18),
            label: Text(context.tr('Trigger')),
          ),
        ],
      ),
    );
  }
}
