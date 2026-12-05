import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/core/api_client.dart';
import 'package:hampanel/core/session.dart';
import 'package:hampanel/features/security/honeypot_page.dart';
import 'package:material_ui/material_ui.dart';

class _Api extends Fake implements ApiClient {
  @override
  Future<dynamic> getJson(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) async => {'qemu': true, 'web_image_ready': true, 'kernel': '/boot/test'};
}

class _Session extends ChangeNotifier implements PanelSession {
  @override
  final ApiClient api = _Api();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final width in [320.0, 900.0]) {
    testWidgets('honeypot controls align at $width logical pixels', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final session = _Session();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => PanelScope(session: session, child: child!),
          home: const HoneypotPage(),
        ),
      );
      await tester.pumpAndSettle();
      final mode = find.byType(DropdownButtonFormField<String>);
      final rebuild = find.widgetWithText(OutlinedButton, '重新构建镜像');
      final start = find.widgetWithText(FilledButton, '启动蜜罐');
      final rectangles = [mode, rebuild, start].map(tester.getRect).toList();
      for (final rect in rectangles) {
        expect(rect.height, 48);
        expect(rect.width, closeTo(rectangles.first.width, 0.01));
      }
      if (width < 720) {
        expect(rectangles[0].bottom, lessThan(rectangles[1].top));
        expect(rectangles[1].bottom, lessThan(rectangles[2].top));
      } else {
        expect(rectangles.map((rect) => rect.top).toSet(), hasLength(1));
      }
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text('SSH 蜜罐').last);
      await tester.pumpAndSettle();
      expect(find.text('构建镜像'), findsOneWidget);
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      expect(tester.takeException(), isNull);
    });
  }
}
