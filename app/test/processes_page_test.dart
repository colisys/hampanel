import 'package:flutter_test/flutter_test.dart';
import 'package:hampanel/core/api_client.dart';
import 'package:hampanel/core/session.dart';
import 'package:hampanel/features/processes/processes_page.dart';
import 'package:material_ui/material_ui.dart';

class _Session extends ChangeNotifier implements PanelSession {
  @override
  final ApiClient api = _ProcessesApi();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ProcessesApi implements ApiClient {
  static const process = {
    'pid': 42,
    'ppid': 1,
    'name': 'test-process',
    'state': 'running',
    'cpu_ticks': 42,
    'command': '/bin/test-process',
  };

  @override
  Future<dynamic> getJson(
    String path, {
    Map<String, String>? query,
    Duration? timeout,
  }) async => switch (path) {
    '/api/v1/processes' => {
      'total': 1,
      'processes': [process],
    },
    '/api/v1/processes/42' => {...process, 'threads': 3},
    _ => throw StateError('Unexpected request: $path'),
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final width in [400.0, 1000.0]) {
    testWidgets('opens process details directly at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final session = _Session();
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PanelScope(
            session: session,
            child: const Scaffold(body: ProcessesPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final action = find.text(width < 720 ? 'test-process' : '查看详情');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byType(ProcessDetailPage), findsOneWidget);
      expect(find.text('线程数'), findsOneWidget);
    });
  }
}
