import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/ui/form_page.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'mobile form keeps actions reachable above keyboard and safe area',
    (tester) async {
      tester.view.physicalSize = const Size(320, 660);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.reset);
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  result = await textInputPage(
                    context,
                    title: '编辑备注',
                    label: '备注',
                    initial: '原始备注',
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '编辑备注'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('原始备注'), findsOneWidget);
      final submit = find.widgetWithText(FilledButton, '确定');
      expect(tester.getBottomLeft(submit).dy, lessThanOrEqualTo(636));
      expect(tester.getSize(submit).height, greaterThanOrEqualTo(48));

      await tester.enterText(find.byType(TextField), '新备注');
      tester.view.padding = const FakeViewPadding();
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(submit).dy, lessThanOrEqualTo(380));
      expect(tester.takeException(), isNull);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(result, '新备注');
      expect(find.text('打开'), findsOneWidget);
    },
  );
}
