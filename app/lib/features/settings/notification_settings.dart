import 'package:material_ui/material_ui.dart';

import '../../core/api_client.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

const _path = '/api/v1/notifications';
const _sections = {
  'Bark': {
    'bark_enabled': '启用 Bark',
    'bark_server': '服务器地址',
    'bark_key': '设备密钥',
    'bark_group': '分组',
    'bark_sound': '提示音',
    'bark_level': '通知级别',
  },
  'ntfy': {
    'ntfy_enabled': '启用 ntfy',
    'ntfy_server': '服务器地址',
    'ntfy_topic': '主题',
    'ntfy_token': '访问令牌（可选）',
    'ntfy_priority': '优先级',
    'ntfy_tags': '标签（逗号分隔）',
  },
  '通知事件': {
    'event_login': '登录',
    'event_ai_command': 'AI 命令',
    'event_service_restart': '服务重启',
    'event_docker_restart': '容器重启',
    'event_availability': '可用性',
    'event_install': '开始安装软件或部署应用',
    'event_process_kill': '发送进程终止信号',
    'event_task_start': '启动其他后台任务',
    'event_cron_change': '新增或删除定时任务',
  },
  '资源告警': {
    'memory_percent': '内存阈值（%）',
    'disk_percent': '磁盘阈值（%）',
    'cooldown_minutes': '冷却时间（分钟）',
  },
};

class NotificationSettings extends StatefulWidget {
  const NotificationSettings({super.key, required this.api});
  final ApiClient api;

  @override
  State<NotificationSettings> createState() => _NotificationSettingsState();
}

class _NotificationSettingsState extends State<NotificationSettings> {
  final _forms = {
    for (final section in _sections.keys) section: GlobalKey<FormState>(),
  };
  late Map<String, dynamic> _saved;
  Map<String, dynamic>? _draft;
  bool _busy = false;
  bool _dirty(String section) =>
      _sections[section]!.keys.any((key) => _draft![key] != _saved[key]);
  String _loadError = '';

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _busy = true);
    try {
      final config = await widget.api.getJson(_path) as Map<String, dynamic>;
      if (mounted) {
        setState(() {
          _saved = Map.of(config);
          _draft = Map.of(config);
          _loadError = '';
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadError = '无法读取通知设置，请检查服务端连接。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit(String section, {bool test = false}) async {
    if (!test && !_forms[section]!.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      if (!test) {
        // The server replaces the full config. Overlay only this card's draft.
        final config = {
          ..._saved,
          for (final key in _sections[section]!.keys)
            if (_draft!.containsKey(key)) key: _draft![key],
        };
        await widget.api.putJson(_path, config);
        if (!mounted) return;
        setState(() => _saved = config);
        _toast('$section 已保存');
      } else {
        final result = await widget.api.postJson('$_path/test', {
          'provider': section.toLowerCase(),
        });
        if (!mounted) return;
        _toast(result['ok'] == true ? '测试通知已发送' : '发送失败，请检查推送服务配置。');
      }
    } catch (_) {
      _toast(test ? '测试请求失败。' : '保存失败，请检查配置和连接。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _change(String key, dynamic value) => setState(() {
    _draft![key] = value;
  });

  Widget _ntfyPriority(String label, Object? value) {
    const priorities = {
      'min': '1 · 最低 (min)',
      'low': '2 · 低 (low)',
      'default': '3 · 默认 (default)',
      'high': '4 · 高 (high)',
      'max': '5 · 最高 (max / urgent)',
    };
    final selected = switch (value?.toString().toLowerCase()) {
      '1' || 'min' => 'min',
      '2' || 'low' => 'low',
      '4' || 'high' => 'high',
      '5' || 'max' || 'urgent' => 'max',
      _ => 'default',
    };
    return DropdownButtonFormField<String>(
      initialValue: selected,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [
        for (final priority in priorities.entries)
          DropdownMenuItem(value: priority.key, child: Text(priority.value)),
      ],
      onChanged: _busy
          ? null
          : (v) {
              if (v != null) _change('ntfy_priority', v);
            },
    );
  }

  Widget _field(String key, String label) {
    final value = _draft![key];
    if (key == 'ntfy_priority') return _ntfyPriority(label, value);
    if (value is bool) {
      return SwitchListTile(
        title: Text(label),
        value: value,
        onChanged: _busy ? null : (v) => _change(key, v),
      );
    }
    final numeric = key.endsWith('_percent') || key == 'cooldown_minutes';
    final provider = key.split('_').first;
    return TextFormField(
      key: ValueKey(key),
      initialValue: value?.toString() ?? '',
      enabled: !_busy,
      decoration: InputDecoration(labelText: label),
      obscureText: key == 'bark_key' || key == 'ntfy_token',
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: numeric ? TextInputType.number : TextInputType.text,
      onChanged: (v) => _change(key, numeric ? int.tryParse(v) : v),
      validator: (input) {
        final v = input ?? '';
        if (numeric) {
          final max = key == 'cooldown_minutes' ? 1440 : 100;
          final n = int.tryParse(v);
          if (n == null || n < 1 || n > max) return '请输入 1 到 $max 的整数';
        }
        if (_draft!['${provider}_enabled'] != true) return null;
        if (key.endsWith('_server')) {
          final uri = Uri.tryParse(v);
          if (uri == null ||
              !{'http', 'https'}.contains(uri.scheme) ||
              uri.host.isEmpty) {
            return '请输入 HTTP 或 HTTPS 地址';
          }
        }
        if (key == 'bark_key' || key == 'ntfy_topic') {
          final max = key == 'bark_key' ? 128 : 64;
          if (v.isEmpty ||
              v.length > max ||
              RegExp('[^A-Za-z0-9_-]').hasMatch(v)) {
            return '请输入 1 到 $max 位字母、数字、下划线或短横线';
          }
        }
        return null;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_draft == null) {
      return _busy
          ? const CircularProgressIndicator()
          : Column(
              children: [
                Text(_loadError),
                TextButton(onPressed: _load, child: const Text('重试')),
              ],
            );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '推送配置保存在当前服务端。请先保存更改，再发送测试通知。',
            style: TextStyle(fontSize: 11.5, color: hampanelMuted),
          ),
          const SizedBox(height: 12),
          // One card per concern, matching the system settings pages: a flat
          // list of 20 fields was hard to scan and gave every provider equal
          // weight.
          for (final section in _sections.entries) ...[
            PanelCard(
              title: section.key,
              child: Form(
                key: _forms[section.key],
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (index, field)
                        in section.value.entries.indexed) ...[
                      if (index > 0) const SizedBox(height: 10),
                      if (!field.key.startsWith('event_') ||
                          _draft!.containsKey(field.key))
                        _field(field.key, field.value),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      children: [
                        FilledButton(
                          onPressed: _busy || !_dirty(section.key)
                              ? null
                              : () => _submit(section.key),
                          child: Text('保存${section.key}'),
                        ),
                        if (section.key == 'Bark' || section.key == 'ntfy')
                          OutlinedButton(
                            onPressed:
                                _busy ||
                                    _dirty(section.key) ||
                                    _saved['${section.key.toLowerCase()}_enabled'] !=
                                        true
                                ? null
                                : () => _submit(section.key, test: true),
                            child: Text('测试 ${section.key}'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (_busy) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
        ],
      ),
    );
  }
}
