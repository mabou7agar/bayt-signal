import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show Bidi, DateFormat;

import '../core/activity_copy.dart';
import '../core/app_strings.dart';
import '../core/theme.dart';
import '../models/system_models.dart';
import '../services/system_controller.dart';

class HistoryScreen extends StatelessWidget {
  final SystemController controller;

  const HistoryScreen({super.key, required this.controller});

  Color _colorForCategory(String category) {
    switch (category) {
      case 'alarm':
        return AppTheme.alarmRed;
      case 'relay':
        return AppTheme.activeGreen;
      case 'sensor':
        return AppTheme.snoozeAmber;
      default:
        return AppTheme.accentCyan;
    }
  }

  IconData _iconForCategory(String category) {
    switch (category) {
      case 'alarm':
        return Icons.notifications_active_rounded;
      case 'relay':
        return Icons.power_settings_new_rounded;
      case 'sensor':
        return Icons.sensors_rounded;
      default:
        return Icons.info_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final events = controller.events;
    return RefreshIndicator(
      onRefresh: controller.refresh,
      child: events.isEmpty
          ? ListView(
              children: [
                SizedBox(height: 80),
                Center(
                  child: Text(
                    context.tr('No activity events yet'),
                    style: TextStyle(color: Colors.white54),
                  ),
                ),
              ],
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: events.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, idx) =>
                  _buildEventTile(context, events[idx]),
            ),
    );
  }

  Widget _buildEventTile(BuildContext context, SystemEventItem event) {
    final color = _colorForCategory(event.category);
    final copy = context.appStrings;
    final title = copy.activityTitle(event);
    final hasOriginal =
        title != event.details && event.details.trim().isNotEmpty;
    final timeStr = DateFormat('MMM d, HH:mm:ss', copy.languageCode)
        .format(event.createdAt.toLocal());
    final metadata = [
      copy.category(event.category),
      if (title == event.details) copy.action(event.action),
      timeStr,
    ].join(' • ');

    return Card(
      child: Semantics(
        hint: hasOriginal
            ? context.tr('Shows the original controller message')
            : null,
        child: ListTile(
          leading: Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: color.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child:
                Icon(_iconForCategory(event.category), color: color, size: 20),
          ),
          title: Text(
            title,
            textDirection: _messageDirection(title),
            style: const TextStyle(color: Colors.white, fontSize: 13.5),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              metadata,
              style: const TextStyle(color: Colors.white54, fontSize: 11.5),
            ),
          ),
          trailing:
              hasOriginal ? const Icon(Icons.chevron_right_rounded) : null,
          onTap:
              hasOriginal ? () => _showOriginal(context, event.details) : null,
        ),
      ),
    );
  }

  TextDirection _messageDirection(String message) =>
      Bidi.startsWithRtl(message) ? TextDirection.rtl : TextDirection.ltr;

  Future<void> _showOriginal(BuildContext context, String details) {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Original activity details')),
        content: SingleChildScrollView(
          child: SelectableText(details,
              textDirection: _messageDirection(details)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
  }
}
