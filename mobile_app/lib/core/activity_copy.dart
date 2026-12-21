import 'package:intl/intl.dart';

import '../models/system_models.dart';
import 'app_strings.dart';

extension ActivityCopy on AppStrings {
  String activityTitle(SystemEventItem event) {
    if (event.category == 'system' && event.action == 'started') {
      return text('Controller started');
    }
    if (languageCode != 'ar') return event.details;

    final kind = (event.category, event.action);
    final summary = switch (kind) {
      ('relay', 'turned_on') => _withName('Turned on {0}', _relay, event),
      ('relay', 'turned_off') => _withName('Turned off {0}', _relay, event),
      ('sensor', 'triggered') =>
        _withName('Activity detected by {0}', _sensorTriggered, event),
      ('sensor', 'updated') =>
        _withName('Updated settings for {0}', _sensorUpdated, event),
      ('sensor', 'added') =>
        text('Added sensor {0}', [deviceLabel(event.details)]),
      ('sensor', 'removed') =>
        text('Removed sensor {0}', [deviceLabel(event.details)]),
      ('alarm', 'triggered') =>
        _withNumber('Alarm triggered on relay {0}', _alarmTriggered, event),
      ('alarm', 'dismissed') =>
        _withNumber('Alarm stopped on relay {0}', _alarmRelay, event),
      ('alarm', 'snoozed') => _snoozeTitle(event),
      _ => null,
    };
    return summary ?? _knownTitles[kind] ?? event.details;
  }

  String? _withName(String message, RegExp pattern, SystemEventItem event) {
    final name = pattern.firstMatch(event.details)?.group(1);
    return name == null ? null : text(message, [deviceLabel(name)]);
  }

  String? _withNumber(String message, RegExp pattern, SystemEventItem event) {
    final value =
        int.tryParse(pattern.firstMatch(event.details)?.group(1) ?? '');
    return value == null ? null : text(message, [value]);
  }

  String? _snoozeTitle(SystemEventItem event) {
    final minutes =
        int.tryParse(_alarmSnooze.firstMatch(event.details)?.group(1) ?? '');
    if (minutes == null) return null;
    final count = text('{0}', [minutes]);
    final duration = Intl.plural(
      minutes,
      locale: languageCode,
      one: 'دقيقة واحدة',
      two: 'دقيقتين',
      few: '$count دقائق',
      other: '$count دقيقة',
    );
    return 'تم تأجيل الإنذار لمدة $duration';
  }
}

// Older Pi logs store their arguments inside free-form details. Read the
// known record formats and leave the original available for troubleshooting.
final _relay = RegExp(r'^Relay \d+ \((.+)\) -> (?:ON|OFF) by ');
final _sensorTriggered = RegExp(r'^(.+) \(BCM \d+\) triggered \(armed=');
final _sensorUpdated = RegExp(r'^(.+): armed=(?:True|False), triggers_alarm=');
final _alarmTriggered = RegExp(r'^Alarm triggered by .+? on Relay (\d+) \[');
final _alarmRelay = RegExp(r'^Alarm on Relay (\d+) closed/dismissed by ');
final _alarmSnooze = RegExp(r'^Alarm on Relay \d+ snoozed for (\d+) min by ');

const _knownTitles = {
  ('relay', 'turned_on'): 'تم تشغيل مرحّل',
  ('relay', 'turned_off'): 'تم إيقاف مرحّل',
  ('relay', 'renamed'): 'تم تغيير اسم مرحّل',
  ('sensor', 'triggered'): 'رصد مستشعر نشاطًا',
  ('sensor', 'updated'): 'تم تحديث إعدادات مستشعر',
  ('alarm', 'triggered'): 'انطلق الإنذار',
  ('alarm', 'dismissed'): 'تم إيقاف الإنذار',
  ('alarm', 'snoozed'): 'تم تأجيل الإنذار',
  ('alarm', 'aux_config'): 'تم تحديث إعدادات سماعة الإنذار',
  ('alarm', 'aux_test'): 'تم اختبار صوت الإنذار',
  ('system', 'service_start'): 'بدأ تشغيل الخدمة',
  ('system', 'setup_completed'): 'اكتمل إعداد النظام',
  ('system', 'setup_reset'): 'تمت إعادة ضبط حالة الإعداد',
  ('system', 'wifi_connected'): 'تم الاتصال بشبكة Wi-Fi',
  ('system', 'ip_configured'): 'تم تحديث عنوان IP',
  ('system', 'dvr_config_updated'): 'تم تحديث إعدادات مسجّل الكاميرات',
  ('system', 'dvr_voice_test'): 'اختبار التنبيه الصوتي للكاميرا',
  ('system', 'update_repo_configured'): 'تم تحديث مصدر تحديثات النظام',
  ('system', 'remote_update'): 'تحديث النظام عن بُعد',
};
