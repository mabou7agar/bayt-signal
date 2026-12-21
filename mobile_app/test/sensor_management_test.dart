import 'dart:convert';

import 'package:father_system_home/core/api_client.dart';
import 'package:father_system_home/core/config_storage.dart';
import 'package:father_system_home/main.dart';
import 'package:father_system_home/models/sensor_management.dart';
import 'package:father_system_home/models/system_models.dart';
import 'package:father_system_home/services/system_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
      'sensor client reads options, reports conflicts and accepts an empty delete',
      () async {
    final requests = <String>[];
    final client = PiApiClient(
      const ConnectionConfig(
        baseUrl: 'http://fixture.test',
        apiKey: 'fake-key',
        cfAccessClientId: '',
        cfAccessClientSecret: '',
        defaultSnoozeMinutes: 5,
        deviceName: 'Test device',
      ),
      httpClient: MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        expect(request.headers['X-API-Key'], 'fake-key');
        if (request.method == 'POST') {
          expect(jsonDecode(request.body), {
            'name': 'Workshop',
            'pin': 24,
            'sensor_type': 'door',
            'active_high': false,
            'pull_up': true,
          });
        }
        return switch (request.method) {
          'GET' => http.Response('{"enabled":true,"available_pins":[24]}', 200),
          'POST' => http.Response('{"detail":"Pin already assigned"}', 409),
          'DELETE' => http.Response('', 204),
          _ => throw StateError('Unexpected request'),
        };
      }),
    );
    addTearDown(client.close);
    expect((await client.fetchSensorOptions()).availablePins, [24]);
    const sensor = SensorInputConfig(
      name: 'Workshop',
      pin: 24,
      sensorType: 'door',
      activeHigh: false,
      pullUp: true,
    );
    await expectLater(
        client.addSensor(sensor),
        throwsA(
          isA<ApiException>()
              .having((error) => error.statusCode, 'status', 409),
        ));
    await client.removeSensor('test-sensor');
    expect(requests, [
      'GET /api/v1/sensors/options',
      'POST /api/v1/sensors',
      'DELETE /api/v1/sensors/test-sensor',
    ]);
  });

  testWidgets('Arabic Sensors adds a disarmed input and confirms removal',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _SensorController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(FatherHomeApp(controller: controller));
    await tester.pumpAndSettle();
    await tester.tap(find.text('المستشعرات'));
    await tester.pumpAndSettle();
    expect(find.text('لا توجد مستشعرات مضافة.'), findsOneWidget);

    await tester.tap(find.text('إضافة مستشعر'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final addButton = find.descendant(
      of: dialog,
      matching: find.widgetWithText(FilledButton, 'إضافة مستشعر'),
    );
    await tester.tap(addButton);
    await tester.pumpAndSettle();
    expect(find.text('أدخل اسم المستشعر.'), findsOneWidget);
    expect(find.text('اختر مدخل GPIO.'), findsOneWidget);

    await tester.enterText(find.byType(TextFormField), 'Workshop');
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('BCM ٢٤').last);
    await tester.pumpAndSettle();
    await tester.tap(addButton);
    await tester.pumpAndSettle();
    expect(controller.sensors.single.pin, 24);
    expect(controller.sensors.single.armed, isFalse);
    expect(find.text('Workshop'), findsOneWidget);

    final manage = find.byTooltip('إدارة Workshop');
    await tester.tap(manage);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إزالة المستشعر'));
    await tester.pumpAndSettle();
    expect(find.text('هل تريد إزالة Workshop؟'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(controller.sensors, hasLength(1));

    await tester.tap(manage);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إزالة المستشعر'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'إزالة المستشعر'));
    await tester.pumpAndSettle();
    expect(controller.sensors, isEmpty);
    expect(find.text('لا توجد مستشعرات مضافة.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _SensorController extends SystemController {
  final _items = <SensorItem>[];

  @override
  ConnectionStatus get connectionStatus => ConnectionStatus.connected;

  @override
  List<SensorItem> get sensors => _items;

  @override
  Future<SensorManagementOptions> fetchSensorOptions() async =>
      const SensorManagementOptions(enabled: true, availablePins: [24]);

  @override
  Future<void> addSensor(SensorInputConfig sensor) async {
    _items.add(SensorItem.fromJson({'id': 'mock-sensor', ...sensor.toJson()}));
    notifyListeners();
  }

  @override
  Future<void> removeSensor(SensorItem sensor) async {
    _items.remove(sensor);
    notifyListeners();
  }
}
