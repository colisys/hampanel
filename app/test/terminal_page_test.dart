import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/features/terminal/terminal_page.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('mobile terminal keeps all actions in one dock', (tester) async {
    tester.view.physicalSize = const Size(320, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TerminalPage(autoConnect: false))),
    );
    final more = find.byTooltip('更多终端操作');
    final dock = tester.getCenter(more).dy;
    for (final label in ['会话', '新建', '外观', '键盘']) {
      final button = find.text(label);
      expect(button, findsOneWidget);
      expect(tester.getCenter(button).dy, closeTo(dock, 24));
    }
    expect(find.text('复制'), findsNothing);
    await tester.tap(more);
    await tester.pumpAndSettle();
    for (final label in ['复制', '粘贴', '清屏', '重连']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
