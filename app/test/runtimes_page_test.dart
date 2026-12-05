import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/core/api_client.dart';
import 'package:hampanel/core/session.dart';
import 'package:hampanel/features/runtimes/runtimes_page.dart';
import 'package:hampanel/ui/form_page.dart';
import 'package:hampanel/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

class _Session extends ChangeNotifier implements PanelSession {
  @override
  final api = _Api();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api implements ApiClient {
  @override
  Future<dynamic> getJson(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) async => switch (path) {
    '/api/v1/runtimes/catalog' => {
      'runtimes': [
        {'id': 'node', 'name': 'Node', 'image': 'node', 'tag': '24'},
      ],
    },
    '/api/v1/runtimes' => {'environments': []},
    '/api/v1/runtimes/catalog/node/tags' => {
      'tags': ['24'],
    },
    _ => throw ArgumentError.value(path),
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final width in [390.0, 1200.0]) {
    testWidgets('runtime creation opens from the correct bar at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 820);
      addTearDown(tester.view.reset);
      final session = _Session();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        PanelScope(
          session: session,
          child: const MaterialApp(home: Scaffold(body: RuntimesPage())),
        ),
      );
      await tester.pumpAndSettle();
      final desktopCreate = find.descendant(
        of: find.byType(PageHeader),
        matching: find.widgetWithText(FilledButton, '新建运行环境'),
      );
      final mobileCreate = find.byTooltip('新建运行环境');
      final desktop = width >= 760;
      expect(desktopCreate, desktop ? findsOneWidget : findsNothing);
      expect(mobileCreate, desktop ? findsNothing : findsOneWidget);
      if (!desktop) {
        expect(
          tester.getCenter(mobileCreate).dy,
          tester.getCenter(find.byType(SubNavMenu)).dy,
        );
      }
      await tester.tap(desktop ? desktopCreate : mobileCreate);
      await tester.pumpAndSettle();
      expect(find.byType(CreateRuntimePage), findsOneWidget);
      expect(find.byType(FormPage), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    });
  }
}
