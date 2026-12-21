import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../core/theme.dart';
import '../models/system_models.dart';

class RelayCard extends StatelessWidget {
  final RelayItem relay;
  final VoidCallback? onToggle;
  final VoidCallback? onRename;

  const RelayCard({
    super.key,
    required this.relay,
    required this.onToggle,
    required this.onRename,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor =
        relay.isAlarmRelay ? AppTheme.alarmRed : AppTheme.activeGreen;
    final borderColor = relay.isOn ? activeColor : AppTheme.cardBorder;
    final bgColor =
        relay.isOn ? activeColor.withOpacity(0.14) : AppTheme.surfaceDark;

    return InkWell(
      onTap: onToggle,
      onLongPress: onRename,
      borderRadius: BorderRadius.circular(18),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: borderColor, width: relay.isOn ? 1.6 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: relay.isOn
                        ? activeColor.withOpacity(0.22)
                        : Colors.white.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    relay.isAlarmRelay
                        ? Icons.notifications_active_rounded
                        : Icons.power_settings_new_rounded,
                    color: relay.isOn ? activeColor : Colors.white70,
                    size: 22,
                  ),
                ),
                Switch(
                  value: relay.isOn,
                  onChanged: onToggle == null ? null : (_) => onToggle!(),
                  activeColor: activeColor,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.appStrings.deviceLabel(relay.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      context.tr('Relay {0} • BCM {1}', [relay.id, relay.pin]),
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11.5,
                      ),
                    ),
                    if (relay.isAlarmRelay) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.alarmRed.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          context.tr('ALARM'),
                          style: TextStyle(
                            color: AppTheme.alarmRed,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
