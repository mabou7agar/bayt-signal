import 'dart:async';
import 'dart:io';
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
const String _androidAlarmIcon = 'ic_stat_bayt_alarm';

/// Handles FCM messages received while the app is in the background or terminated.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
  } on FirebaseException catch (error) {
    if (error.code != 'duplicate-app') rethrow;
  }
  // APNs already presents visible alerts while iOS is in the background.
  if (Platform.isIOS && message.notification != null) return;
  if (Platform.isAndroid) {
    await NotificationService._initializeLocal();
    await NotificationService._configureAndroidAlarmChannel();
  }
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
          DarwinNotificationAction.plain(
            kActionSnooze,
            copy.text('Snooze'),
            options: {DarwinNotificationActionOption.authenticationRequired},
          ),
          DarwinNotificationAction.plain(
            kActionDismiss,
            copy.text('Close Alarm'),
            options: {
              DarwinNotificationActionOption.authenticationRequired,
              DarwinNotificationActionOption.destructive,
            },
          ),
        ],
        options: {DarwinNotificationCategoryOption.hiddenPreviewShowTitle},
      );

  static Future<void> _initializeLocal() async {
    const androidInit = AndroidInitializationSettings(_androidAlarmIcon);

    final iosInit = DarwinInitializationSettings(
      // The system permission prompt runs after the first app frame.
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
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
  }

  static Future<void> initialize() async {
    if (_initialized) return;
    try {
      await _initializeLocal();
      await _configureAndroidAlarmChannel();
    } on Exception catch (error) {
      debugPrint('Local notification setup failed: ${error.runtimeType}');
    }

    // Keep controller access available if push notifications cannot initialize.
    try {
      await Firebase.initializeApp();
      _firebaseAvailable = true;
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
        onAlarmPushReceived?.call(message.data);
        await handleIncomingPayload(message.data);
      });
    } on Exception catch (error) {
      debugPrint('Firebase notification setup failed: ${error.runtimeType}');
    }
    _initialized = true;
  }

  static Future<void> requestPermissions() async {
    try {
      if (Platform.isAndroid) {
        await _local.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      } else if (Platform.isIOS) {
        await _local.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
      }
    } on Exception catch (error) {
      debugPrint('Notification permission request failed: ${error.runtimeType}');
    }
  }

  static Future<void> _configureAndroidAlarmChannel() async {
    final androidPlugin = _local.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin == null) return;
    final copy = await _localizedCopy();
    await androidPlugin.createNotificationChannel(
      AndroidNotificationChannel(
        kAlarmChannelId,
        copy.text(kAlarmChannelName),
        description: copy.text('Urgent alerts from your home controller'),
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: Int64List.fromList([0, 700, 300, 700, 300, 1000]),
        audioAttributesUsage: AudioAttributesUsage.alarm,
      ),
    );
  }

  static Future<String?> getFcmToken() async {
    if (!_firebaseAvailable) return null;
    try {
      final messaging = FirebaseMessaging.instance;
      if (Platform.isIOS) {
        // APNs registration can finish after the first controller connection.
        var apnsToken = await messaging.getAPNSToken();
        for (var attempt = 0; apnsToken == null && attempt < 8; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 1));
          apnsToken = await messaging.getAPNSToken();
        }
        if (apnsToken == null) {
          debugPrint('APNs token unavailable for notification registration.');
          return null;
        }
      }
      return await messaging.getToken();
    } on Exception catch (error) {
      debugPrint('Could not get a push token: ${error.runtimeType}');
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
      icon: _androidAlarmIcon,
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
          cancelNotification: false,
        ),
        AndroidNotificationAction(
          kActionDismiss,
          copy.text('Close Alarm'),
          showsUserInterface: false,
          cancelNotification: false,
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
      icon: _androidAlarmIcon,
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
