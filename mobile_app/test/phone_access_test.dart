import 'package:father_system_home/main.dart';
import 'package:father_system_home/models/system_models.dart';
import 'package:father_system_home/services/system_controller.dart';
import 'package:father_system_home/widgets/relay_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('selected phone can control just the assigned relay and sensor', (
    tester,
  ) async {
    final controller = _PhoneController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(FatherHomeApp(controller: controller));
    await tester.pumpAndSettle();
    final cards = find.byType(RelayCard);
    await tester.ensureVisible(cards.first);
    expect(tester.widget<RelayCard>(cards.first).onToggle, isNotNull);
    expect(tester.widget<RelayCard>(cards.first).onRename, isNull);
    expect(tester.widget<RelayCard>(cards.last).onToggle, isNull);

    await tester.tap(find.text('المستشعرات'));
    await tester.pumpAndSettle();
    expect(find.text('إضافة مستشعر'), findsNothing);
    final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect(switches, hasLength(2));
    expect(switches.first.onChanged, isNotNull);
    expect(switches.last.onChanged, isNull);
    expect(tester.takeException(), isNull);
  });
}

class _PhoneController extends SystemController {
  @override
  ConnectionStatus get connectionStatus => ConnectionStatus.connected;

  @override
  PhoneAccess get phoneAccess =>
      const PhoneAccess('selected', relayIds: {1}, sensorIds: {'front_door'});

  @override
  List<RelayItem> get relays => [
    RelayItem.fromJson({'id': 1, 'name': 'Entry', 'pin': 17}),
    RelayItem.fromJson({'id': 2, 'name': 'Workshop', 'pin': 22}),
  ];

  @override
  List<SensorItem> get sensors => [
    SensorItem.fromJson({'id': 'front_door', 'name': 'Entry sensor', 'pin': 5}),
    SensorItem.fromJson({
      'id': 'workshop',
      'name': 'Workshop sensor',
      'pin': 6,
    }),
  ];
}
