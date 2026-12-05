import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/core/api_client.dart';
import 'package:hampanel/core/session.dart';
import 'package:hampanel/features/cron/cron_page.dart';
import 'package:material_ui/material_ui.dart';

class _Api extends Fake implements ApiClient {
  Object? posted;
  @override
  Future<dynamic> getJson(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) async => {
    'panelJobs': [
      {'group': 'Renew', 'id': 'cert-renew', 'label': 'All'},
      {
        'group': 'Renew',
        'id': 'cert-renew:example.org',
        'label': 'example.org',
      },
      {'group': 'Restart', 'id': 'restart-nginx', 'label': 'Nginx'},
    ],
  };
  @override
  Future<dynamic> postJson(
    String path,
    Object? body, {
    Map<String, String>? query,
    Duration? timeout,
  }) async {
    posted = body;
  }
}

class _Session extends ChangeNotifier implements PanelSession {
  @override
  final _Api api = _Api();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('mobile panel editor opens a page, supports back, and submits', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = _Session();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => PanelScope(session: session, child: child!),
        home: const Scaffold(body: CronPage()),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> openEditor() async {
      await tester.tap(find.text('新增任务').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '面板任务'));
      await tester.pumpAndSettle();
    }

    await openEditor();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.widgetWithText(AppBar, '新增面板任务'), findsOneWidget);
    final dropdowns = find.byType(DropdownButtonFormField<String>);
    expect(dropdowns, findsNWidgets(2));
    expect(
      tester.getTopLeft(dropdowns.at(1)).dy -
          tester.getBottomLeft(dropdowns.first).dy,
      greaterThanOrEqualTo(16),
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(CronPage), findsOneWidget);
    expect(session.api.posted, isNull);

    await openEditor();
    final create = find.text('创建');
    await tester.ensureVisible(create);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(find.byType(CronPage), findsOneWidget);
    expect(session.api.posted, {
      'schedule': '0 3 * * *',
      'kind': 'panel',
      'jobId': 'cert-renew',
    });
  });

  for (final width in [390.0, 1280.0]) {
    testWidgets('ordinary job opens an independent editor at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final session = _Session();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => PanelScope(session: session, child: child!),
          home: const Scaffold(body: CronPage()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('新增任务').last);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '新增计划任务'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, '普通任务'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '新增普通任务'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      final commandField = find.widgetWithText(TextFormField, '命令');
      await tester.ensureVisible(commandField);
      await tester.enterText(commandField, '  echo backup  ');
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();
      expect(find.byType(CronPage), findsOneWidget);
      expect(session.api.posted, {
        'schedule': '0 3 * * *',
        'command': 'echo backup',
        'kind': 'user',
      });
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'switching group resets the target and posts only its catalog ID',
    (tester) async {
      final session = _Session();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => PanelScope(session: session, child: child!),
          home: const Scaffold(body: CronPage()),
        ),
      );
      await tester.pumpAndSettle();
      for (final text in [
        '新增任务',
        '面板任务',
        'All',
        'example.org',
        'Renew',
        'Restart',
        '创建',
      ]) {
        final item = find.text(text).last;
        await tester.ensureVisible(item);
        await tester.tap(item);
        await tester.pumpAndSettle();
        if (text == '面板任务') {
          expect(find.widgetWithText(AppBar, '新增面板任务'), findsOneWidget);
          expect(find.byType(AlertDialog), findsNothing);
        }
      }
      expect(session.api.posted, {
        'schedule': '0 3 * * *',
        'kind': 'panel',
        'jobId': 'restart-nginx',
      });
    },
  );
}
