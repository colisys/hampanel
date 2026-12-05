import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/core/api_client.dart';
import 'package:hampanel/core/session.dart';
import 'package:hampanel/features/databases/database_dialogs.dart';
import 'package:hampanel/features/databases/databases_page.dart';
import 'package:hampanel/ui/layout.dart';
import 'package:hampanel/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

class _Session extends ChangeNotifier implements PanelSession {
  @override
  final api = _Api();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api implements ApiClient {
  final reads = <String>[];
  final terminals = <String?>[];
  final items = <Map<String, dynamic>>[
    {
      'id': 'r-1',
      'name': 'cache',
      'engine': 'redis',
      'mode': 'host',
      'host': 'localhost',
      'port': 6379,
    },
  ];

  @override
  Future<dynamic> getJson(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) async {
    reads.add(path);
    return <String, dynamic>{'items': items};
  }

  @override
  Future<WebSocket> openTerminal({
    required int cols,
    required int rows,
    String? redisId,
  }) {
    terminals.add(redisId);
    return Completer<WebSocket>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('Redis registration submits port 6379 without an ACL user', (
    tester,
  ) async {
    Map<String, dynamic>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await databaseDialog(context, '实例', '保存', [
                  'port',
                  'user',
                ], instance: true);
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MySQL').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Redis').last);
    await tester.pumpAndSettle();
    expect(find.text('6379'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?['engine'], 'redis');
    expect(result?['port'], 6379);
    expect(result?['user'], '');
    expect(result?['mode'], 'host');
  });

  testWidgets('phone footer puts categories and registration on the same row', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      PanelScope(
        session: _Session(),
        child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
      ),
    );
    await tester.pumpAndSettle();
    final category = find.byType(SubNavMenu);
    final register = find.byTooltip('登记实例');
    expect(find.byType(ActionDock), findsNothing);
    expect(tester.getCenter(category).dy, tester.getCenter(register).dy);
    expect(
      tester.getCenter(category).dx,
      lessThan(tester.getCenter(register).dx),
    );
    await tester.tap(category);
    await tester.pumpAndSettle();
    await tester.tap(find.text('GraphQL').last);
    await tester.pumpAndSettle();
    expect(find.text('GraphQL 连接'), findsOneWidget);
    expect(register, findsNothing);
    await tester.tap(find.byType(SubNavMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SQLite').last);
    await tester.pumpAndSettle();
    await tester.tap(register);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('受管主机上的 SQLite 文件绝对路径'), findsOneWidget);
    expect(find.text('连接方式'), findsNothing);
  });

  testWidgets('desktop categories share the header registration action', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    final session = _Session();
    addTearDown(session.dispose);
    await tester.pumpWidget(
      PanelScope(
        session: session,
        child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
      ),
    );
    await tester.pumpAndSettle();

    final rail = find.byType(SubNav);
    final header = find.byType(PageHeader);
    final register = find.descendant(
      of: header,
      matching: find.widgetWithText(FilledButton, '登记实例'),
    );
    final refresh = find.descendant(
      of: header,
      matching: find.byType(PageRefreshButton),
    );
    expect(rail, findsOneWidget);
    expect(register, findsOneWidget);
    expect(tester.getCenter(rail).dx, lessThan(tester.getCenter(header).dx));
    expect(
      tester.getCenter(register).dx,
      lessThan(tester.getCenter(refresh).dx),
    );

    Finder category(String label) =>
        find.descendant(of: rail, matching: find.text(label));
    await tester.tap(category('GraphQL'));
    await tester.pumpAndSettle();
    expect(find.text('GraphQL 连接'), findsOneWidget);
    expect(register, findsNothing);
    await tester.tap(category('SQLite'));
    await tester.pumpAndSettle();
    expect(tester.widget<PageHeader>(header).title, 'SQLite');
    await tester.tap(register);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('受管主机上的 SQLite 文件绝对路径'), findsOneWidget);
  });

  testWidgets('opening Redis connects xterm without loading SQL data', (
    tester,
  ) async {
    final session = _Session();
    final api = session.api as _Api;
    await tester.pumpWidget(
      PanelScope(
        session: session,
        child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('cache'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(TerminalView), findsOneWidget);
    expect(api.terminals, ['r-1']);
    expect(api.reads, ['/api/v1/databases/instances']);
  });

  testWidgets('empty instance list uses the shared empty state', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final session = _Session();
    (session.api as _Api).items.clear();
    await tester.pumpWidget(
      PanelScope(
        session: session,
        child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.text('还没有数据库实例'), findsOneWidget);
    expect(
      find.text('登记一个 MySQL、PostgreSQL、Redis 或 SQLite 实例，由面板管理连接与备份。'),
      findsOneWidget,
    );
  });

  testWidgets('filtered engine shows the category empty state', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final session = _Session();
    await tester.pumpWidget(
      PanelScope(
        session: session,
        child: const MaterialApp(home: Scaffold(body: DatabasesPage())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SubNavMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MySQL').last);
    await tester.pumpAndSettle();
    expect(find.byType(EmptyState), findsOneWidget);
    expect(find.text('该分类下没有数据库实例'), findsOneWidget);
    expect(find.text('切换到「全部」查看其它引擎。'), findsOneWidget);
    expect(find.text('cache'), findsNothing);
  });
}
