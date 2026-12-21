import 'package:father_system_home/core/config_storage.dart';
import 'package:father_system_home/main.dart';
import 'package:father_system_home/models/controller_admin_models.dart';
import 'package:father_system_home/models/system_models.dart';
import 'package:father_system_home/services/system_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _openSettings(
  WidgetTester tester,
  _AdminFixture controller,
) async {
  addTearDown(controller.dispose);
  await tester.pumpWidget(FatherHomeApp(controller: controller));
  await tester.pumpAndSettle();
  await tester.tap(find.text('الإعدادات'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  testWidgets('restricted phones do not get controller administration', (
    tester,
  ) async {
    await _openSettings(tester, _AdminFixture(PhoneAccess.viewOnly));
    expect(find.text('الهواتف المقترنة'), findsNothing);
    expect(find.text('إعدادات مسجّل الكاميرات'), findsNothing);
    expect(find.text('إضافة مرحّل'), findsNothing);
  });

  testWidgets('Full access can generate and cancel a phone invitation', (
    tester,
  ) async {
    final controller = _AdminFixture(PhoneAccess.full);
    await _openSettings(tester, controller);
    await tester.tap(find.text('الهواتف المقترنة'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('إقران هاتف آخر'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'New phone');
    await tester.tap(find.text('إنشاء رمز QR للإعداد'));
    await tester.pumpAndSettle();
    expect(controller.invitedLabel, 'New phone');
    expect(find.text('نسخ رابط الإعداد'), findsOneWidget);
    final cancel = find.text('إلغاء الدعوة');
    await tester.scrollUntilVisible(
      cancel,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(controller.cancelledInvite, isTrue);
    expect(find.text('إنشاء رمز QR للإعداد'), findsOneWidget);
  });

  testWidgets(
    'Full access can save a relay only after explicit pin and polarity selection',
    (tester) async {
      final controller = _AdminFixture(PhoneAccess.full);
      await _openSettings(tester, controller);
      final add = find.text('إضافة مرحّل');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'New relay');
      final addButton = find.widgetWithText(FilledButton, 'إضافة مرحّل');
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(controller.addedRelay, isNull);
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('BCM ١٢').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<bool>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('تنشيط بالمستوى المرتفع').last);
      await tester.pumpAndSettle();
      await tester.tap(addButton);
      await tester.pumpAndSettle();
      expect(controller.addedRelay, isNull);
      await tester.tap(
        find.descendant(of: find.byType(AlertDialog), matching: addButton),
      );
      await tester.pumpAndSettle();
      expect(controller.addedRelay?.toJson(), {
        'name': 'New relay',
        'pin': 12,
        'active_low': false,
      });
    },
  );

  testWidgets('Full access can assign a specific relay to a paired phone', (
    tester,
  ) async {
    final controller = _AdminFixture(PhoneAccess.full);
    await _openSettings(tester, controller);
    await tester.tap(find.text('الهواتف المقترنة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guest phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('عرض فقط'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('أجهزة محددة').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Workshop'));
    await tester.pumpAndSettle();
    final save = find.text('حفظ الصلاحيات');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    await tester.pump();
    expect(controller.savedGrant?.access.role, 'selected');
    expect(controller.savedGrant?.access.relayIds, {2});
    expect(find.text('Guest phone'), findsOneWidget);
  });

  testWidgets('Full access can save a camera motion rule and target relay', (
    tester,
  ) async {
    final controller = _AdminFixture(PhoneAccess.full);
    await _openSettings(tester, controller);
    await tester.tap(find.text('إعدادات مسجّل الكاميرات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Front Gate'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(SwitchListTile, 'تشغيل المرحّل عند رصد الحركة'),
    );
    await tester.pumpAndSettle();
    final relay = find.byType(DropdownButtonFormField<int>);
    await tester.ensureVisible(relay);
    await tester.tap(relay);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Workshop').last);
    await tester.pumpAndSettle();
    final save = find.text('حفظ إعدادات الكاميرا');
    await tester.scrollUntilVisible(
      save,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(controller.savedCamera?.index, 0);
    expect(controller.savedCamera?.relayId, 2);
    expect(controller.savedCamera?.triggersAlarm, isTrue);
    expect(find.text('Front Gate'), findsOneWidget);
  });

  testWidgets('cancelling the camera alarm test does not activate a relay', (
    tester,
  ) async {
    final controller = _AdminFixture(PhoneAccess.full);
    await _openSettings(tester, controller);
    await tester.tap(find.text('إعدادات مسجّل الكاميرات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Front Gate'));
    await tester.pumpAndSettle();
    final testAlarm = find.widgetWithText(OutlinedButton, 'اختبار الإنذار');
    await tester.scrollUntilVisible(
      testAlarm,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(testAlarm);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(controller.didTestAlarm, isFalse);
  });

  testWidgets('forgetting a paired phone requires confirmation', (
    tester,
  ) async {
    final controller = _AdminFixture(PhoneAccess.full);
    await _openSettings(tester, controller);
    await tester.tap(find.text('الهواتف المقترنة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guest phone'));
    await tester.pumpAndSettle();
    final forget = find.text('إلغاء إقران الهاتف');
    await tester.tap(forget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(controller.forgotPhone, isFalse);
    await tester.tap(forget);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'إلغاء إقران الهاتف'));
    await tester.pumpAndSettle();
    expect(controller.forgotPhone, isTrue);
    expect(find.text('Guest phone'), findsNothing);
  });
}

class _AdminFixture extends SystemController {
  _AdminFixture(this.phoneAccess);

  @override
  final PhoneAccess phoneAccess;
  PhoneGrant? savedGrant;
  DvrCameraOptions? savedCamera;
  bool forgotPhone = false;
  bool didTestAlarm = false;
  String? invitedLabel;
  bool cancelledInvite = false;
  GpioRelayDraft? addedRelay;

  @override
  ConnectionStatus get connectionStatus => ConnectionStatus.connected;

  @override
  ConnectionConfig get config => const ConnectionConfig(
    baseUrl: 'https://192.168.50.20:8443',
    localCertificate: 'fixture',
    apiKey: 'fixture',
    cfAccessClientId: '',
    cfAccessClientSecret: '',
    defaultSnoozeMinutes: 5,
    deviceName: 'Fixture phone',
  );

  @override
  List<RelayItem> get relays => [
    RelayItem.fromJson({'id': 1, 'name': 'Entrance', 'pin': 17}),
    RelayItem.fromJson({'id': 2, 'name': 'Workshop', 'pin': 22}),
  ];

  @override
  Future<List<PairedPhone>> fetchPairedPhones() async =>
      forgotPhone ? [] : [_guest];

  @override
  Future<void> forgetPhone(String id) async {
    forgotPhone = id == _guest.id;
  }

  @override
  Future<void> triggerDvrAlarm(int channel) async {
    didTestAlarm = true;
  }

  @override
  Future<PhoneInvitation> invitePhone(String label) async {
    invitedLabel = label;
    return const PhoneInvitation('fatherhome://pair?fixture', [
      '10',
      '01',
    ], 120);
  }

  @override
  Future<void> cancelPhoneInvitation() async {
    cancelledInvite = true;
  }

  @override
  Future<GpioRelayOptions> fetchRelayOptions() async =>
      const GpioRelayOptions(true, [12, 16]);

  @override
  Future<void> addGpioRelay(GpioRelayDraft draft) async {
    addedRelay = draft;
  }

  PairedPhone get _guest => PairedPhone(
    id: 'fixture-phone',
    label: 'Guest phone',
    registeredName: null,
    access: savedGrant?.access ?? PhoneAccess.viewOnly,
  );

  @override
  Future<PairedPhone> savePhoneGrant(String id, PhoneGrant grant) async {
    savedGrant = grant;
    return _guest;
  }

  @override
  Future<DvrAdminConfig> fetchDvrConfig() async => _dvr;

  @override
  Future<DvrAdminConfig> saveDvrCamera(DvrCameraOptions options) async {
    savedCamera = options;
    return _dvr;
  }

  DvrAdminConfig get _dvr => DvrAdminConfig(
    options: const DvrOptions(
      ip: '192.168.0.18',
      port: 80,
      username: 'fixture',
      cooldown: 5,
      volume: 80,
      voice: 'en',
      speed: 155,
      bridgeEnabled: true,
    ),
    cameras: [
      savedCamera ??
          const DvrCameraOptions(
            index: 0,
            name: 'Front Gate',
            voiceEnabled: true,
            phrase: 'Gate',
            triggersAlarm: false,
            relayId: 1,
            pulse: false,
            delay: 0,
            pulseOn: 5,
            pulseOff: 3,
            repeats: 0,
            autoStop: 0,
          ),
    ],
    hasPassword: true,
    status: 'active',
    restartResult: 'mock_restarted',
  );
}
