import 'dart:collection';

import 'package:father_system_home/core/activity_copy.dart';
import 'package:father_system_home/core/app_strings.dart';
import 'package:father_system_home/core/config_storage.dart';
import 'package:father_system_home/main.dart';
import 'package:father_system_home/models/system_models.dart';
import 'package:father_system_home/services/notification_service.dart';
import 'package:father_system_home/services/system_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('The app defaults to Arabic and remembers English and System',
      (tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    final controller = SystemController();
    addTearDown(controller.dispose);
    await controller.init();
    await tester.pumpWidget(FatherHomeApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('إشارة البيت'), findsOneWidget);
    final headerLogo = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(Image),
    );
    expect(
      tester.widget<Image>(headerLogo).image,
      isA<ResizeImage>().having(
        (image) => image.imageProvider,
        'source',
        const AssetImage('assets/bayt-signal.png'),
      ),
    );
    await tester.tap(find.text('فتح إعدادات الاتصال'));
    await tester.pumpAndSettle();

    final settings = find.byKey(const ValueKey('app-language'));
    expect(find.text('اللغة'), findsOneWidget);
    expect(Directionality.of(tester.element(settings)), TextDirection.rtl);
    expect(tester.widget<DropdownButton<String>>(settings).value, 'ar');
    await tester.tap(settings);
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();

    final restarted = SystemController();
    addTearDown(restarted.dispose);
    await restarted.init();
    await tester
        .pumpWidget(FatherHomeApp(key: UniqueKey(), controller: restarted));
    await tester.pumpAndSettle();
    expect(find.text('Bayt Signal'), findsOneWidget);
    expect(find.text('Open Connection Settings'), findsOneWidget);
    await tester.tap(find.text('Open Connection Settings'));
    await tester.pumpAndSettle();
    await tester.tap(settings);
    await tester.pumpAndSettle();
    await tester.tap(find.text('System language').last);
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<String>>(settings).value, '');
    expect(Directionality.of(tester.element(settings)), TextDirection.ltr);

    final followsDevice = SystemController();
    addTearDown(followsDevice.dispose);
    await followsDevice.init();
    expect(followsDevice.language.value, isNull);
    await tester.pumpWidget(
      FatherHomeApp(key: UniqueKey(), controller: followsDevice),
    );
    await tester.pumpAndSettle();
    expect(find.text('Open Connection Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Arabic device locale displays dashboard, sensors, history and alarm in RTL',
      (tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [
      Locale('ar', 'EG')
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _DemoController();
    addTearDown(controller.dispose);
    await controller.updateLanguage(null);
    await tester.pumpWidget(FatherHomeApp(controller: controller));
    await tester.binding.setLocale('ar', 'EG');
    await tester.pumpAndSettle();

    final dashboard = find.text('التحكم في المرحّلات');
    await tester.scrollUntilVisible(dashboard, 70,
        scrollable: find.byType(Scrollable).first);
    expect(dashboard, findsOneWidget);
    expect(Directionality.of(tester.element(dashboard)), TextDirection.rtl);
    expect(find.text('إضاءة المدخل'), findsOneWidget);
    await tester.tap(find.text('المستشعرات'));
    await tester.pumpAndSettle();
    expect(find.text('مستشعر الباب الأمامي'), findsOneWidget);
    expect(find.text('Workshop Door'), findsOneWidget);
    await tester.tap(find.text('النشاط'));
    await tester.pumpAndSettle();
    final relayEvent = find.text('تم تشغيل إضاءة المدخل');
    expect(relayEvent, findsOneWidget);
    expect(find.text('تم تحديث إعدادات مستشعر الباب الأمامي'), findsOneWidget);
    expect(find.text('تم تأجيل الإنذار لمدة ٦٠ دقيقة'), findsOneWidget);
    expect(find.text('Custom system message'), findsOneWidget);
    expect(find.text(_relayEventDetails), findsNothing);
    await tester.tap(relayEvent);
    await tester.pumpAndSettle();
    expect(find.text('التفاصيل الأصلية للنشاط'), findsOneWidget);
    final originalDetails = find.byWidgetPredicate(
      (widget) => widget is SelectableText && widget.data == _relayEventDetails,
    );
    expect(originalDetails, findsOneWidget);
    expect(tester.widget<SelectableText>(originalDetails).textDirection,
        TextDirection.ltr);
    final dialog = find.byType(AlertDialog);
    await tester.tap(find.text(
      MaterialLocalizations.of(tester.element(dialog)).closeButtonLabel,
    ));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);

    await controller.updateLanguage('en');
    await tester.pumpAndSettle();
    final originalRelay = find.widgetWithText(ListTile, _relayEventDetails);
    expect(originalRelay, findsOneWidget);
    expect(tester.widget<ListTile>(originalRelay).onTap, isNull);
    await controller.updateLanguage('ar');
    await tester.pumpAndSettle();

    controller.showAlarm();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('إنذار المنزل نشط'), findsOneWidget);
    await tester.tap(find.text('٥ د'));
    await tester.pumpAndSettle();
    expect(controller.snoozedFor, 5);
    expect(tester.takeException(), isNull);
  });

  test('activity summaries handle Pi log formats and older detail text', () {
    const copy = AppStrings('ar');
    const samples = [
      (
        'relay',
        'turned_off',
        'Relay 1 (Workshop) -> OFF by mobile_app',
        'تم إيقاف Workshop'
      ),
      (
        'sensor',
        'triggered',
        'Hallway Motion (PIR) (BCM 6) triggered (armed=True)',
        'رصد مستشعر حركة الممر نشاطًا'
      ),
      (
        'alarm',
        'triggered',
        'Alarm triggered by dvr_ch0 on Relay 1 [continuous]',
        'انطلق الإنذار على المرحّل ١'
      ),
      (
        'alarm',
        'dismissed',
        'Alarm on Relay 1 closed/dismissed by mobile_app',
        'تم إيقاف الإنذار على المرحّل ١'
      ),
      (
        'sensor',
        'triggered',
        'Legacy sensor activity details',
        'رصد مستشعر نشاطًا'
      ),
    ];
    for (final (category, action, details, expected) in samples) {
      final event = SystemEventItem(
        id: 1,
        category: category,
        action: action,
        details: details,
        createdAt: DateTime.utc(2026),
      );
      expect(copy.activityTitle(event), expected, reason: details);
    }
  });

  test('activity snooze uses the Arabic duration forms', () {
    const copy = AppStrings('ar');
    const durations = {
      1: 'دقيقة واحدة',
      2: 'دقيقتين',
      5: '٥ دقائق',
      10: '١٠ دقائق',
      60: '٦٠ دقيقة',
    };
    for (final MapEntry(key: minutes, value: duration) in durations.entries) {
      final event = SystemEventItem(
        id: 1,
        category: 'alarm',
        action: 'snoozed',
        details: 'Alarm on Relay 1 snoozed for $minutes min by mobile_app',
        createdAt: DateTime.utc(2026),
      );
      expect(copy.activityTitle(event), 'تم تأجيل الإنذار لمدة $duration');
    }
  });

  test('alarm notifications use localized text and preserve the iOS category',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
    dispatcher.localeTestValue = const Locale('en');
    addTearDown(dispatcher.clearLocaleTestValue);
    IOSFlutterLocalNotificationsPlugin.registerWith();

    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await NotificationService.showSnoozedNotification(null, minutes: 60);
    await ConfigStorage().saveLanguage('en');
    Future<void> showAlarm() => NotificationService.showAlarmNotification(
          title: 'ALARM TRIGGERED',
          body: null,
          relayId: 2,
        );
    await showAlarm();
    await ConfigStorage().saveLanguage(null);
    await showAlarm();
    FlutterSecureStorage.setMockInitialValues(_UnreadableSecureStorage());
    await showAlarm();

    expect(calls.map((call) => call.method), List.filled(4, 'show'));
    final arabic = calls.first.arguments as Map;
    expect(arabic['title'], 'الإنذار في وضع الغفوة');
    expect(arabic['body'], 'غفوة لمدة ٦٠ د. المرحّل متوقف.');
    expect((arabic['platformSpecifics'] as Map)['categoryIdentifier'],
        'ALARM_CATEGORY_AR');
    for (final call in calls.skip(1)) {
      final english = call.arguments as Map;
      expect(english['body'], 'Relay 2 is active');
      expect((english['platformSpecifics'] as Map)['categoryIdentifier'],
          'ALARM_CATEGORY');
    }
  });
}

class _UnreadableSecureStorage extends UnmodifiableMapView<String, String> {
  _UnreadableSecureStorage() : super(const {});

  @override
  String? operator [](Object? key) {
    throw PlatformException(code: 'storage-unavailable');
  }
}

const _relayEventDetails = 'Relay 1 (Entrance Light) -> ON by mobile_app';

class _DemoController extends SystemController {
  final _data = SystemSnapshot.fromJson({
    'hardware_driver': 'mock_gpio',
    'relays': [
      {'id': 1, 'name': 'Entrance Light', 'pin': 17},
      {'id': 4, 'name': 'سماعة الإنذار', 'pin': 23, 'is_alarm_relay': true},
    ],
    'sensors': [
      {'id': 'sensor_door_main', 'name': 'Front Door Contact', 'pin': 5},
      {'id': 'workshop', 'name': 'Workshop Door', 'pin': 6},
    ],
    'recent_events': [
      {
        'id': 1,
        'category': 'relay',
        'action': 'turned_on',
        'details': _relayEventDetails,
        'created_at': '2026-12-21T08:00:00Z',
      },
      {
        'id': 2,
        'category': 'sensor',
        'action': 'updated',
        'details': 'Front Door Contact: armed=False, triggers_alarm=True',
        'created_at': '2026-12-21T07:59:00Z',
      },
      {
        'id': 3,
        'category': 'alarm',
        'action': 'snoozed',
        'details':
            'Alarm on Relay 1 snoozed for 60 min by mobile_app (count=1)',
        'created_at': '2026-12-21T07:58:00Z',
      },
      {
        'id': 4,
        'category': 'system',
        'action': 'plugin_event',
        'details': 'Custom system message',
        'created_at': '2026-12-21T07:57:00Z',
      },
    ],
  });
  AlarmStatus _alarm = const AlarmStatus.idle();
  int? snoozedFor;

  @override
  ConnectionStatus get connectionStatus => ConnectionStatus.connected;
  @override
  List<RelayItem> get relays => _data.relays;
  @override
  List<SensorItem> get sensors => _data.sensors;
  @override
  List<SystemEventItem> get events => _data.recentEvents;
  @override
  AlarmStatus get alarm => _alarm;

  void showAlarm() {
    _alarm = const AlarmStatus(
      phase: AlarmPhase.triggered,
      alarmRelayId: 4,
      snoozeCount: 0,
      defaultSnoozeMinutes: 5,
    );
    notifyListeners();
  }

  @override
  Future<void> snoozeAlarm({int? minutes}) async {
    snoozedFor = minutes;
  }
}
