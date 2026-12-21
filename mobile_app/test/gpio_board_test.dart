import 'package:father_system_home/main.dart';
import 'package:father_system_home/services/system_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const english = (
    language: 'en',
    sensors: 'Sensors',
    board: 'GPIO board',
    zoomIn: 'Zoom in',
    fit: 'Fit diagram',
    direction: TextDirection.ltr,
  );
  const arabic = (
    language: 'ar',
    sensors: 'المستشعرات',
    board: 'لوحة GPIO',
    zoomIn: 'تكبير',
    fit: 'ملاءمة المخطط',
    direction: TextDirection.rtl,
  );

  for (final copy in [arabic, english]) {
    testWidgets('Offline GPIO board opens and zooms in ${copy.language}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final controller = SystemController()..language.value = copy.language;
      addTearDown(controller.dispose);

      await tester.pumpWidget(FatherHomeApp(controller: controller));
      await tester.pumpAndSettle();
      expect(controller.connectionStatus, ConnectionStatus.unconfigured);
      await tester.tap(find.text(copy.sensors));
      await tester.pumpAndSettle();
      await tester.tap(find.text(copy.board));
      await tester.pumpAndSettle();

      final viewer = find.byType(InteractiveViewer);
      final transform =
          tester.widget<InteractiveViewer>(viewer).transformationController!;
      expect(Directionality.of(tester.element(viewer)), copy.direction);
      final image = tester.widget<Image>(
        find.descendant(of: viewer, matching: find.byType(Image)),
      );
      expect(image.image, const AssetImage('assets/gpio-pinout.png'));
      final content = await rootBundle.load('assets/gpio-pinout.png');
      expect(content.getUint32(16), 2064);
      expect(content.getUint32(20), 1185);

      await tester.tap(find.byTooltip(copy.zoomIn));
      await tester.pumpAndSettle();
      expect(transform.value.getMaxScaleOnAxis(), greaterThan(1));
      final initialTranslation = transform.value.getTranslation();
      await tester.drag(viewer, const Offset(-30, 0));
      await tester.pumpAndSettle();
      expect(
        transform.value.getTranslation().x,
        lessThan(initialTranslation.x),
      );

      await tester.tap(find.byTooltip(copy.fit));
      await tester.pumpAndSettle();
      expect(transform.value, Matrix4.identity());
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(viewer, findsNothing);
      expect(find.text(copy.board), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
