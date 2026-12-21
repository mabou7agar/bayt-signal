import 'package:flutter/material.dart';

import '../core/app_strings.dart';
import '../core/theme.dart';
import '../models/system_models.dart';

class AlarmOverlayScreen extends StatefulWidget {
  final AlarmStatus alarm;
  final Future<void> Function(int minutes) onSnooze;
  final Future<void> Function() onDismiss;

  const AlarmOverlayScreen({
    super.key,
    required this.alarm,
    required this.onSnooze,
    required this.onDismiss,
  });

  @override
  State<AlarmOverlayScreen> createState() => _AlarmOverlayScreenState();
}

class _AlarmOverlayScreenState extends State<AlarmOverlayScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _handleSnooze(int mins) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await widget.onSnooze(mins);
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _handleDismiss() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await widget.onDismiss();
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1A080A),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.alarmRed.withOpacity(0.24),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppTheme.alarmRed),
                    ),
                    child: Text(
                      context.tr(
                          'RELAY {0} ENERGIZED', [widget.alarm.alarmRelayId]),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon:
                        const Icon(Icons.close_rounded, color: Colors.white70),
                  ),
                ],
              ),
              const Spacer(),
              ScaleTransition(
                scale: Tween<double>(begin: 0.92, end: 1.08).animate(
                  CurvedAnimation(parent: _pulse, curve: Curves.easeInOut),
                ),
                child: Container(
                  width: 132,
                  height: 132,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppTheme.alarmRed.withOpacity(0.22),
                    border: Border.all(color: AppTheme.alarmRed, width: 3),
                  ),
                  child: const Icon(
                    Icons.notifications_active_rounded,
                    size: 64,
                    color: AppTheme.alarmRed,
                  ),
                ),
              ),
              const SizedBox(height: 28),
              Text(
                context.tr('HOME ALARM TRIGGERED'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                widget.alarm.message ??
                    context.tr('Alarm relay is currently ON'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 16,
                ),
              ),
              if (widget.alarm.source != null) ...[
                const SizedBox(height: 6),
                Text(
                  '${context.appStrings.alarmPattern(widget.alarm)} • ${context.tr("Source: {0}", [
                        widget.alarm.source
                      ])}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 13,
                  ),
                ),
              ],
              const Spacer(),
              Text(
                context.tr('SNOOZE ALARM (TURNS RELAY OFF TEMPORARILY)'),
                style: TextStyle(
                  color: Colors.white60,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [5, 10, 15].map((mins) {
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: OutlinedButton(
                        onPressed:
                            _submitting ? null : () => _handleSnooze(mins),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.snoozeAmber,
                          side: const BorderSide(color: AppTheme.snoozeAmber),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          context.tr('{0}m', [mins]),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _submitting ? null : _handleDismiss,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.alarmRed,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: _submitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.power_settings_new_rounded, size: 24),
                  label: Text(
                    context.tr('CLOSE / DISMISS ALARM'),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
