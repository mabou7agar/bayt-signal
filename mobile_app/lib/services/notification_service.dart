import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../core/api_client.dart';
import '../core/app_strings.dart';
import '../core/config_storage.dart';

const String kAlarmChannelId = 'father_home_alarm_channel';
const String kAlarmChannelName = 'Home Alarm Alerts';
const String kIosAlarmCategory = 'ALARM_CATEGORY';
const String _iosArabicAlarmCategory = 'ALARM_CATEGORY_AR';
const int kAlarmNotificationId = 9001;
const String kActionSnooze = 'snooze';
const String kActionDismiss = 'dismiss';

/// Handles FCM messages received while the app is in the background or terminated.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
  } catch (_) {}
  await NotificationService.handleIncomingPayload(message.data);
}

/// Handles Snooze / Close Alarm button taps directly from the lock screen / notification shade
/// even when the app is terminated.
@pragma('vm:entry-point')
Future<void> notificationTapBackground(NotificationResponse response) async {
  WidgetsFlutterBinding.ensureInitialized();
  final actionId = response.actionId;
  if (actionId == kActionSnooze || actionId == kActionDismiss) {
    await NotificationService.executeRemoteAlarmAction(actionId!);
  }
}

class NotificationService {
  NotificationService._();

  static final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;
  static bool _firebaseAvailable = false;

  static void Function(String actionId)? onForegroundAction;
  static void Function(Map<String, dynamic> data)? onAlarmPushReceived;

  static bool get firebaseAvailable => _firebaseAvailable;

  static Future<AppStrings> _localizedCopy() async {
    final platformLocale = PlatformDispatcher.instance.locale;
    try {
      final language = await ConfigStorage().loadLanguage();
      return AppStrings.forLocale(
          language == null ? platformLocale : Locale(language));
    } catch (_) {
      return AppStrings.forLocale(platformLocale);
    }
  }

  static String _alarmCategory(AppStrings copy) =>
      copy.languageCode == 'ar' ? _iosArabicAlarmCategory : kIosAlarmCategory;

  static DarwinNotificationCategory _category(AppStrings copy) =>
      DarwinNotificationCategory(
        _alarmCategory(copy),
        actions: [
          DarwinNotificationAction.plain(kActionSnooze, copy.text('Snooze')),
          DarwinNotificationAction.plain(
            kActionDismiss,
            copy.text('Close Alarm'),
            options: {DarwinNotificationActionOption.destructive},
          ),
        ],
        options: {DarwinNotificationCategoryOption.hiddenPreviewShowTitle},
      );

  static Future<void> initialize() async {
    if (_initialized) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');

    final iosInit = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
      notificationCategories: [
        _category(const AppStrings('en')),
        _category(const AppStrings('ar'))
      ],
    );

    await _local.initialize(
      InitializationSettings(android: androidInit, iOS: iosInit),
      onDidReceiveNotificationResponse: (NotificationResponse response) async {
        final actionId = response.actionId;
        if (actionId == kActionSnooze || actionId == kActionDismiss) {
          if (onForegroundAction != null) {
            onForegroundAction!(actionId!);
          } else {
            await executeRemoteAlarmAction(actionId!);
          }
        }
      },
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );

    // Create dedicated high-importance Android alarm notification channel
    final androidPlugin = _local.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin != null) {
      final copy = await _localizedCopy();
      await androidPlugin.requestNotificationsPermission();
      await androidPlugin.createNotificationChannel(
        AndroidNotificationChannel(
          kAlarmChannelId,
          copy.text(kAlarmChannelName),
          description: copy.text(
              'Urgent alerts from your home controller'),
          importance: Importance.max,
          playSound: true,
          enableVibration: true,
          vibrationPattern: Int64List.fromList([0, 700, 300, 700, 300, 1000]),
          audioAttributesUsage: AudioAttributesUsage.alarm,
        ),
      );
    }

    // Initialize Firebase Messaging gracefully (allows app to run in WebSocket-only mode before Firebase config is added)
    try {
      await Firebase.initializeApp();
      _firebaseAvailable = true;

      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        sound: true,
        badge: true,
        criticalAlert: true,
      );

      FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
        await handleIncomingPayload(message.data);
        onAlarmPushReceived?.call(message.data);
      });
    } catch (_) {
      _firebaseAvailable = false;
    }

    _initialized = true;
  }

  static Future<String?> getFcmToken() async {
    if (!_firebaseAvailable) return null;
    try {
      return await FirebaseMessaging.instance.getToken();
    } catch (_) {
      return null;
    }
  }

  static Stream<String>? get onTokenRefresh {
    if (!_firebaseAvailable) return null;
    return FirebaseMessaging.instance.onTokenRefresh;
  }

  static Future<void> handleIncomingPayload(Map<String, dynamic> data) async {
    final event = (data['event'] ?? '').toString();
    if (event == 'alarm_triggered') {
      final title = (data['title'] ?? 'HOME ALARM ACTIVE').toString();
      final body =
          (data['body'] ?? 'The controller’s alarm relay is active').toString();
      final snoozeMinutes =
          int.tryParse((data['default_snooze_minutes'] ?? '5').toString()) ?? 5;
      await showAlarmNotification(
        title: title,
        body: body,
        snoozeMinutes: snoozeMinutes,
      );
    } else if (event == 'alarm_dismissed') {
      await cancelAlarmNotification();
    } else if (event == 'alarm_snoozed') {
      final msg = (data['message'] ?? 'Alarm snoozed').toString();
      await showSnoozedNotification(msg);
    }
  }

  static Future<void> showAlarmNotification({
    required String title,
    required String? body,
    int? relayId,
    int snoozeMinutes = 5,
  }) async {
    final copy = await _localizedCopy();
    final androidDetails = AndroidNotificationDetails(
      kAlarmChannelId,
      copy.text(kAlarmChannelName),
      channelDescription: copy
          .text('Urgent alerts from your home controller'),
      importance: Importance.max,
      priority: Priority.max,
      category: AndroidNotificationCategory.alarm,
      fullScreenIntent: true,
      ongoing: true,
      autoCancel: false,
      visibility: NotificationVisibility.public,
      audioAttributesUsage: AudioAttributesUsage.alarm,
      additionalFlags: Int32List.fromList(
          <int>[4]), // FLAG_INSISTENT (repeats sound until handled)
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          kActionSnooze,
          copy.text('Snooze {0}m', [snoozeMinutes]),
          showsUserInterface: false,
          cancelNotification: true,
        ),
        AndroidNotificationAction(
          kActionDismiss,
          copy.text('Close Alarm'),
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );

    final iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
      categoryIdentifier: _alarmCategory(copy),
    );

    await _local.show(
      kAlarmNotificationId,
      copy.text(title),
      body == null
          ? copy.text(
              relayId == null
                  ? 'The controller’s alarm relay is active'
                  : 'Relay {0} is active',
              [relayId])
          : copy.text(body),
      NotificationDetails(android: androidDetails, iOS: iosDetails),
      payload: 'alarm',
    );
  }

  static Future<void> showSnoozedNotification(String? message,
      {int? minutes}) async {
    final copy = await _localizedCopy();
    final androidDetails = AndroidNotificationDetails(
      kAlarmChannelId,
      copy.text(kAlarmChannelName),
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
      ongoing: false,
      autoCancel: true,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction(
          kActionDismiss,
          copy.text('Close Alarm'),
          showsUserInterface: false,
          cancelNotification: true,
        ),
      ],
    );

    final iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentSound: false,
      categoryIdentifier: _alarmCategory(copy),
    );

    await _local.show(
      kAlarmNotificationId,
      copy.text('Alarm Snoozed'),
      minutes == null
          ? copy.text(message ?? 'Alarm snoozed')
          : copy.text('Snoozed for {0} min (Relay OFF)', [minutes]),
      NotificationDetails(android: androidDetails, iOS: iosDetails),
    );
  }

  static Future<void> cancelAlarmNotification() async {
    await _local.cancel(kAlarmNotificationId);
  }

  /// Calls the saved controller connection directly from a notification action.
  static Future<void> executeRemoteAlarmAction(String actionId) async {
    final storage = ConfigStorage();
    final config = await storage.load();
    if (!config.isConfigured) return;

    PiApiClient? api;
    try {
      api = PiApiClient(config);
      if (actionId == kActionSnooze) {
        await api.snoozeAlarm(minutes: config.defaultSnoozeMinutes);
        await showSnoozedNotification(null,
            minutes: config.defaultSnoozeMinutes);
      } else if (actionId == kActionDismiss) {
        await api.dismissAlarm();
        await cancelAlarmNotification();
      }
    } catch (_) {
      // Ignore background network failure; user can open app to retry
    } finally {
      api?.close();
    }
  }
}
