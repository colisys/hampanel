import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/features/ai/ai_page.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('AI starter examples fade and stay scrollable above keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiPage(
            loadConfig: () async => null,
            readKey: () async => throw StateError('提示内容较长' * 30),
            loadConversations: () async => [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final previous = find.text('试试：查看磁盘占用');
    final current = find.text('试试：列出失败的服务');
    await tester.scrollUntilVisible(
      previous,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    expect(previous, findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 150));
    expect(previous, findsOneWidget);
    expect(current, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 250));
    expect(previous, findsNothing);

    tester.view.viewInsets = const FakeViewPadding(bottom: 365);
    await tester.pumpAndSettle();
    final send = find.text('发送');
    expect(tester.getBottomLeft(send).dy, lessThanOrEqualTo(235));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
