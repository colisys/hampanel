import 'package:material_ui/material_ui.dart';

import '../../core/models/store_app.dart';
import '../../ui/form_page.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

Future<Map<String, String>?> showDeployPage(
  BuildContext context,
  StoreApp app,
) {
  return pushFormPage<Map<String, String>>(
    context,
    (_) => _DeployPage(app: app),
  );
}

class _DeployPage extends StatefulWidget {
  const _DeployPage({required this.app});

  final StoreApp app;

  @override
  State<_DeployPage> createState() => _DeployPageState();
}

class _DeployPageState extends State<_DeployPage> {
  late final _controllers = <String, TextEditingController>{
    for (final param in widget.app.params)
      param.key: TextEditingController(text: param.defaultValue),
  };

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return FormPage(
      title: Text('部署 ${app.name}'),
      maxWidth: 520,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, <String, String>{
            for (final entry in _controllers.entries)
              entry.key: entry.value.text.trim(),
          }),
          child: const Text('部署'),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '容器通过当前容器引擎（Docker/Podman）的 Compose 启动。端口冲突或镜像拉取失败会在结果中显示。',
            style: TextStyle(fontSize: 11.5, color: hampanelMuted, height: 1.5),
          ),
          const SizedBox(height: 16),
          for (final param in app.params) ...[
            TextField(
              controller: _controllers[param.key],
              keyboardType: param.isPort
                  ? TextInputType.number
                  : param.isPassword
                  ? TextInputType.visiblePassword
                  : TextInputType.text,
              decoration: InputDecoration(
                labelText: param.label,
                hintText: param.isPassword ? '留空自动生成随机密码' : null,
                helperText: param.isPassword ? '部署完成后会显示实际使用的密码' : null,
              ),
            ),
            const SizedBox(height: 12),
          ],
        ],
      ),
    );
  }
}

Future<void> showDeployedDialog(
  BuildContext context,
  String appName,
  List<dynamic> params,
  String output,
) async {
  final rows = <Widget>[];
  for (final item in params.whereType<Map<String, dynamic>>()) {
    final key = item['key'] as String? ?? '';
    final value = item['value'] as String? ?? '';
    final secret = item['secret'] as bool? ?? false;
    rows.add(
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 110,
              child: Text(
                key,
                style: TextStyle(fontSize: 11.5, color: hampanelMuted),
              ),
            ),
            Expanded(
              child: SelectableText(
                value,
                style: monospace.copyWith(
                  fontSize: 12,
                  color: secret ? hampanelAccent : hampanelInk,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('$appName 部署结果'),
      content: DialogBody(
        maxWidth: 760,
        maxHeight: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (rows.isNotEmpty) ...[
                const Text(
                  '参数',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                ...rows,
                const SizedBox(height: 8),
              ],
              const Text(
                '输出',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              SelectableText(output, style: monospace),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

Future<void> showOutputDialog(
  BuildContext context,
  String title,
  String output,
) async {
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: DialogBody(
        maxWidth: 820,
        maxHeight: 500,
        child: SingleChildScrollView(
          child: SelectableText(
            output.isEmpty ? '（无输出）' : output,
            style: monospace,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
