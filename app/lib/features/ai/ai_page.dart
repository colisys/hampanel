import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/ai_config.dart';
import '../../core/ai_conversations.dart';
import '../../core/api_client.dart';
import '../../core/keychain.dart';
import '../../core/session.dart';
import '../../ui/form_page.dart';
import '../../ui/markdown.dart';
import '../../ui/theme.dart';
import '../../ui/layout.dart';
import '../../ui/widgets.dart';
import 'ai_client.dart';
import '../../core/ai_context.dart';
import 'ai_tools.dart';

const _systemPrompt = '''
你是 Hampanel 服务器管理助手。规则：
1. 只能通过提供的工具操作服务器，禁止请求或执行任意 shell、脚本或系统命令。
2. 删除文件和目录只能通过 delete_path，内容会进入回收站，绝不可要求永久删除。
3. 所有修改类工具以及 read_file 都会由用户人工审核；如果用户拒绝，不要重复请求。
   日志读取工具会把内容交给用户预检和修改，助手只应使用最终返回的文本。
4. 不要猜测服务器状态，先调用只读工具确认。
5. 绝不能通过计划任务、写文件或其他方式执行任意 shell 命令。
5. 使用中文回答，简洁说明将要做什么和执行结果。
''';

class AiPage extends StatefulWidget {
  const AiPage({
    super.key,
    this.active = true,
    this.loadConfig = AiConfig.load,
    this.readKey = AiKeychain.readKey,
    this.loadConversations = ConversationStore.load,
  });

  /// IndexedStack 会构建所有隐藏页；本地钥匙串只在页签激活时读取。
  final bool active;
  final Future<AiConfig?> Function() loadConfig;
  final Future<String?> Function() readKey;
  final Future<List<AiConversation>> Function() loadConversations;

  @override
  State<AiPage> createState() => _AiPageState();
}

class _AiPageState extends State<AiPage> {
  final _client = AiClient();
  final _inputController = TextEditingController();
  final _conversations = <AiConversation>[];
  String? _activeId;
  final _tools = buildAiTools();
  final _toolsByName = <String, AiTool>{};

  AiConfig? _config;
  bool _loading = true;
  bool _sending = false;
  int _requestId = 0;
  ConversationEntry? _pendingPlaceholder;
  bool _keyPresent = false;
  String? _keychainError;
  String? _error;

  List<Map<String, dynamic>> _chatHistory = [];
  List<Map<String, dynamic>> _responsesInput = [];

  AiConversation? get _active {
    for (final conversation in _conversations) {
      if (conversation.id == _activeId) return conversation;
    }
    return _conversations.isEmpty ? null : _conversations.first;
  }

  List<ConversationEntry> get _messages =>
      _active?.entries ?? const <ConversationEntry>[];

  ApiClient get _api => PanelScope.of(context).api;

  @override
  void initState() {
    super.initState();
    for (final tool in _tools) {
      _toolsByName[tool.name] = tool;
    }
    if (widget.active) _loadConfig();
  }

  @override
  void didUpdateWidget(covariant AiPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active && !_configLoaded) {
      _loadConfig();
    }
  }

  bool _configLoaded = false;

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    _configLoaded = true;
    final config = await widget.loadConfig() ?? AiConfig.defaults();
    String? key;
    String? keyError;
    try {
      key = await widget.readKey();
    } catch (error) {
      keyError = error.toString();
    }
    final stored = _conversations.isEmpty
        ? await widget.loadConversations()
        : const <AiConversation>[];
    if (!mounted) return;
    setState(() {
      _config = config;
      _keyPresent = key != null && key.isNotEmpty;
      _keychainError = keyError;
      _loading = false;
      if (_conversations.isEmpty) {
        _conversations.addAll(stored);
        if (_conversations.isEmpty) {
          _conversations.add(_newConversation());
        }
        final current = _active;
        _activeId = current?.id;
        _chatHistory = List<Map<String, dynamic>>.from(
          current?.chatHistory ?? const [],
        );
        _responsesInput = List<Map<String, dynamic>>.from(
          current?.responsesInput ?? const [],
        );
      }
    });
    AiToolPreferences.apply(config, _tools);
  }

  Future<void> _openConfig() async {
    final config = _config ?? AiConfig.defaults();
    var baseUrl = config.baseUrl;
    var model = config.model;
    var key = '';
    var protocol = config.protocol;

    final saved = await pushFormPage<bool>(
      context,
      (context) => StatefulBuilder(
        builder: (context, setPageState) => FormPage(
          title: const Text('AI 配置'),
          maxWidth: 560,
          actions: [
            TextButton(
              onPressed: () async {
                try {
                  await AiKeychain.deleteKey();
                  if (context.mounted) Navigator.pop(context, false);
                  await _loadConfig();
                } catch (error) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text(error.toString())));
                  }
                }
              },
              child: const Text('清除密钥'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('保存'),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '配置保存在管理端；API 密钥只写入操作系统钥匙串，不写入配置文件。',
                style: TextStyle(
                  fontSize: 11.5,
                  color: hampanelMuted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: protocol,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '协议'),
                items: const [
                  DropdownMenuItem(
                    value: 'chat_completions',
                    child: Text(
                      'Chat Completions',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DropdownMenuItem(
                    value: 'responses',
                    child: Text('Responses', overflow: TextOverflow.ellipsis),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setPageState(() => protocol = value);
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: baseUrl,
                onChanged: (value) => baseUrl = value,
                decoration: const InputDecoration(
                  labelText: 'Base URL',
                  hintText: 'https://api.openai.com/v1',
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: model,
                onChanged: (value) => model = value,
                decoration: const InputDecoration(labelText: '模型'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                onChanged: (value) => key = value,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  hintText: _keyPresent ? '已保存在系统钥匙串，留空保持不变' : '输入 API Key',
                ),
              ),
              if (_keychainError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _keychainError!,
                  style: TextStyle(fontSize: 11.5, color: hampanelDanger),
                ),
              ],
              if (_keyPresent) ...[
                const SizedBox(height: 6),
                Text(
                  '密钥已在系统钥匙串中。',
                  style: TextStyle(fontSize: 11, color: hampanelMuted),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (saved == true && mounted) {
      baseUrl = baseUrl.trim();
      model = model.trim();
      key = key.trim();
      final uri = Uri.tryParse(baseUrl);
      if (uri == null ||
          (uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.host.isEmpty) {
        _toast('Base URL 必须是有效的 http(s) 地址');
      } else if (model.isEmpty) {
        _toast('模型不能为空');
      } else {
        final updated = AiConfig(
          protocol: protocol,
          baseUrl: baseUrl,
          model: model,
          enabledTools: AiToolPreferences.enabled.value.toList(),
          sensitivePaths: AiToolPreferences.sensitivePaths.value.toList(),
        );
        try {
          if (key.isNotEmpty) {
            await AiKeychain.writeKey(key);
          }
          await updated.save();
          await _loadConfig();
          _toast('AI 配置已保存');
        } catch (error) {
          _toast(error.toString());
        }
      }
    }
  }

  void _resetChat() {
    _startConversation();
  }

  AiConversation _newConversation() => AiConversation(
    id: newConversationId(),
    title: '新对话',
    updatedAt: DateTime.now().millisecondsSinceEpoch,
  );

  void _startConversation() {
    final conversation = _newConversation();
    setState(() {
      _conversations.insert(0, conversation);
      _activeId = conversation.id;
      _chatHistory = [];
      _responsesInput = [];
      _error = null;
    });
    _persist();
  }

  void _selectConversation(String id) {
    for (final conversation in _conversations) {
      if (conversation.id != id) continue;
      setState(() {
        _activeId = id;
        _chatHistory = List<Map<String, dynamic>>.from(
          conversation.chatHistory,
        );
        _responsesInput = List<Map<String, dynamic>>.from(
          conversation.responsesInput,
        );
        _error = null;
      });
      return;
    }
  }

  Future<void> _deleteConversation(String id) async {
    setState(() {
      _conversations.removeWhere((conversation) => conversation.id == id);
      if (_conversations.isEmpty) {
        _conversations.add(_newConversation());
      }
      final current = _active;
      _activeId = current?.id;
      _chatHistory = List<Map<String, dynamic>>.from(
        current?.chatHistory ?? const [],
      );
      _responsesInput = List<Map<String, dynamic>>.from(
        current?.responsesInput ?? const [],
      );
    });
    await _persist();
  }

  Future<void> _persist() async {
    final active = _active;
    if (active != null) {
      active.chatHistory
        ..clear()
        ..addAll(_chatHistory);
      active.responsesInput
        ..clear()
        ..addAll(_responsesInput);
    }
    await ConversationStore.save(_conversations);
  }

  Future<void> _send() async {
    final text = _inputController.text.trim();
    if (text.isEmpty || _sending) return;
    final requestId = ++_requestId;
    final config = _config;
    final conversation = _active;
    if (config == null || !_keyPresent) {
      _toast('请先配置 Base URL、模型和 API Key');
      await _openConfig();
      return;
    }
    if (conversation == null) return;

    final key = await AiKeychain.readKey();
    if (key == null || key.isEmpty) {
      _toast('系统钥匙串中没有 API Key');
      return;
    }
    if (!mounted || requestId != _requestId) return;

    _inputController.clear();
    if (conversation.title == '新对话') {
      conversation.title = text.length > 18
          ? '${text.substring(0, 18)}…'
          : text;
    }
    conversation.updatedAt = DateTime.now().millisecondsSinceEpoch;
    setState(() {
      _sending = true;
      _error = null;
      conversation.entries.add(ConversationEntry(role: 'user', text: text));
    });

    if (config.protocol == 'responses') {
      _responsesInput.add({'role': 'user', 'content': text});
    } else {
      if (_chatHistory.isEmpty) {
        _chatHistory.add({'role': 'system', 'content': _systemPrompt});
      }
      _chatHistory.add({'role': 'user', 'content': text});
    }

    final activeTools = _tools
        .where((tool) => AiToolPreferences.enabled.value.contains(tool.name))
        .toList();
    final activeNames = activeTools.map((tool) => tool.name).toSet();

    try {
      var iterations = 0;
      while (iterations < 6) {
        if (requestId != _requestId) break;
        iterations += 1;
        final placeholder = ConversationEntry(
          role: 'assistant',
          text: 'AI 思考中…',
        );
        _pendingPlaceholder = placeholder;
        setState(() => conversation.entries.add(placeholder));
        var streamed = false;
        var clearedPlaceholder = false;

        final reply = config.protocol == 'responses'
            ? await _client.responses(
                config,
                key,
                _systemPrompt,
                _responsesInput,
                activeTools
                    .map((tool) => responsesToolSpec(_toolSchema(tool)))
                    .toList(),
              )
            : await _client.chatCompletionsStream(
                config,
                key,
                _chatHistory,
                activeTools
                    .map((tool) => chatToolSpec(_toolSchema(tool)))
                    .toList(),
                (delta) {
                  if (!mounted || requestId != _requestId) return;
                  streamed = true;
                  setState(() {
                    if (!clearedPlaceholder) {
                      placeholder.text = '';
                      clearedPlaceholder = true;
                      if (_pendingPlaceholder == placeholder) {
                        _pendingPlaceholder = null;
                      }
                    }
                    placeholder.text += delta;
                  });
                },
              );

        if (requestId != _requestId) return;
        if (!streamed) {
          final answer = reply.text;
          if (answer != null && answer.isNotEmpty) {
            setState(() => placeholder.text = answer);
          } else {
            setState(() => conversation.entries.remove(placeholder));
          }
        } else if (placeholder.text.trim().isEmpty) {
          setState(() => conversation.entries.remove(placeholder));
        }

        if (reply.toolCalls.isEmpty) {
          if (config.protocol == 'responses') {
            for (final item in reply.outputItems) {
              if (item['type'] == 'message') _responsesInput.add(item);
            }
          } else if (reply.assistantMessage != null) {
            _chatHistory.add(reply.assistantMessage!);
          }
          break;
        }

        if (config.protocol == 'responses') {
          for (final item in reply.outputItems) {
            if (item['type'] == 'function_call') {
              _responsesInput.add({
                'type': 'function_call',
                'call_id': item['call_id'] ?? item['id'],
                'name': item['name'],
                'arguments': item['arguments'] ?? '{}',
              });
            }
          }
        } else if (reply.assistantMessage != null) {
          _chatHistory.add(reply.assistantMessage!);
        }

        for (final call in reply.toolCalls) {
          if (requestId != _requestId) break;
          final tool = _toolsByName[call.name];
          String result;
          if (tool == null || !activeNames.contains(call.name)) {
            result = jsonEncode({
              'ok': false,
              'error': '工具未启用或不存在: ${call.name}',
            });
          } else if (tool.review != null) {
            // High-risk reads (logs) are fetched into the editor first; the
            // user can redact or edit before the assistant sees them.
            if (!mounted) break;
            try {
              final reviewed = await tool.review!(
                context,
                _api,
                call.arguments,
              );
              if (reviewed == null) {
                result = jsonEncode({'ok': false, 'error': '用户取消了本次读取'});
                _appendToolNotice('已取消：${tool.summary(call.arguments)}');
              } else {
                result = reviewed;
                _appendToolNotice('人工预检后发送：${tool.summary(call.arguments)}');
              }
            } catch (error) {
              result = jsonEncode({'ok': false, 'error': describeError(error)});
              _appendToolNotice('预检失败：${tool.summary(call.arguments)}');
            }
          } else if (tool.mutating ||
              tool.highRisk ||
              (tool.requiresApproval?.call(call.arguments) ?? false)) {
            // High-risk tools are never auto-run, even if a future variant is
            // marked read-only: they touch data that may be sensitive or give
            // root-level side effects, so every call needs a human decision.
            final approved = await _approve(tool, call.arguments);
            if (!approved) {
              result = jsonEncode({'ok': false, 'error': '用户拒绝执行该操作'});
              _appendToolNotice('已拒绝：${tool.summary(call.arguments)}');
            } else {
              result = await AiRequestContext.run(
                () => _executeTool(tool, call.arguments),
              );
              _appendToolNotice('已执行：${tool.summary(call.arguments)}');
            }
          } else {
            result = await _executeTool(tool, call.arguments);
            _appendToolNotice('已读取：${tool.summary(call.arguments)}');
          }

          if (config.protocol == 'responses') {
            _responsesInput.add({
              'type': 'function_call_output',
              'call_id': call.id,
              'output': result,
            });
          } else {
            _chatHistory.add({
              'role': 'tool',
              'tool_call_id': call.id,
              'content': result,
            });
          }
        }
      }

      if (iterations >= 6) {
        _appendAssistant('已达到工具调用次数上限，请缩小任务范围后重试。');
      }
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() => _error = error.toString());
      _appendAssistant('请求失败：$error');
    } finally {
      conversation.updatedAt = DateTime.now().millisecondsSinceEpoch;
      if (mounted && requestId == _requestId) {
        setState(() {
          _pendingPlaceholder = null;
          _sending = false;
        });
      }
      await _persist();
    }
  }

  void _stop() {
    if (!_sending) return;
    _requestId += 1;
    final pending = _pendingPlaceholder;
    setState(() {
      if (pending != null && pending.text == 'AI 思考中…') {
        pending.text = '已停止';
      }
      _pendingPlaceholder = null;
      _sending = false;
    });
  }

  Future<String> _executeTool(
    AiTool tool,
    Map<String, dynamic> arguments,
  ) async {
    try {
      return await tool.run(_api, arguments);
    } catch (error) {
      return jsonEncode({'ok': false, 'error': error.toString()});
    }
  }

  Future<bool> _approve(AiTool tool, Map<String, dynamic> arguments) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('AI 请求执行操作'),
        content: DialogBody(
          maxWidth: 620,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tool.summary(arguments),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: hampanelSurfaceAlt,
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: hampanelBorder),
                ),
                child: SelectableText(
                  const JsonEncoder.withIndent('  ').convert(arguments),
                  style: monospace.copyWith(fontSize: 11.5),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '所有修改类操作与敏感读取都需要人工审核。删除只会移动到回收站，不存在 shell 工具。',
                style: TextStyle(fontSize: 11.5, color: hampanelMuted),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('批准执行'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _appendAssistant(String text) {
    final conversation = _active;
    if (!mounted || conversation == null) return;
    setState(
      () => conversation.entries.add(
        ConversationEntry(role: 'assistant', text: text),
      ),
    );
  }

  void _appendToolNotice(String text) {
    final conversation = _active;
    if (!mounted || conversation == null) return;
    setState(
      () =>
          conversation.entries.add(ConversationEntry(role: 'tool', text: text)),
    );
  }

  Map<String, dynamic> _toolSchema(AiTool tool) => {
    'name': tool.name,
    'description': tool.description,
    'parameters': tool.parameters,
  };

  Future<void> _copyConversation() async {
    final conversation = _active;
    if (conversation == null || conversation.entries.isEmpty) return;
    final buffer = StringBuffer()
      ..writeln(conversation.title)
      ..writeln();
    for (final entry in conversation.entries) {
      final role = switch (entry.role) {
        'user' => '用户',
        'tool' => '工具',
        _ => '助手',
      };
      buffer
        ..writeln('[$role]')
        ..writeln(entry.text)
        ..writeln();
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString().trimRight()));
    _toast('已复制整个对话');
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < kCompactBreakpoint;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Column(
      children: [
        PageHeader(
          title: 'AI 助手',
          subtitle: compact ? null : '白名单工具 · 修改需人工批准',
          actions: [
            IconButton(
              tooltip: '复制整个对话',
              onPressed: _messages.isEmpty ? null : _copyConversation,
              icon: const Icon(Icons.copy_all_outlined, size: 20),
            ),
            IconButton(
              tooltip: '配置',
              onPressed: _openConfig,
              icon: const Icon(Icons.settings_outlined, size: 20),
            ),
            IconButton(
              tooltip: '新对话',
              onPressed: _startConversation,
              icon: const Icon(Icons.add_comment_outlined, size: 20),
            ),
            IconButton(
              tooltip: '清空当前对话',
              onPressed: _resetChat,
              icon: const Icon(Icons.delete_sweep_outlined, size: 20),
            ),
            if (compact)
              IconButton(
                tooltip: '对话列表',
                onPressed: _openConversationPicker,
                icon: const Icon(Icons.forum_outlined, size: 20),
              ),
          ],
        ),
        if (_loading)
          const Expanded(child: LoadingView())
        else ...[
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!compact) ...[
                  SizedBox(width: 230, child: _conversationList()),
                  VerticalDivider(width: 1, color: hampanelBorder),
                ],
                Expanded(
                  child: Column(
                    children: [
                      Expanded(
                        child: CustomScrollView(
                          slivers: [
                            if (_keychainError != null || !_keyPresent)
                              SliverToBoxAdapter(child: _keyWarning()),
                            if (_error != null)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: pageContentPadding(context),
                                  child: Text(
                                    _error!,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: hampanelDanger,
                                    ),
                                  ),
                                ),
                              ),
                            if (_messages.isEmpty)
                              SliverFillRemaining(
                                hasScrollBody: false,
                                child: EmptyState(
                                  icon: Icons.auto_awesome,
                                  title: '用一句话管理服务器',
                                  message: '仅调用白名单工具，修改需人工批准。',
                                  action: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      _AiPromptCarousel(active: widget.active),
                                      if (_config != null && _keyPresent)
                                        TextButton(
                                          onPressed: _openConfig,
                                          child: const Text('配置 AI 服务'),
                                        ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              SliverPadding(
                                padding: pageContentPadding(
                                  context,
                                  top: 0,
                                ).copyWith(bottom: 12),
                                sliver: SliverList.builder(
                                  itemCount: _messages.length,
                                  itemBuilder: (context, index) =>
                                      _bubble(_messages[index]),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Container(
                        padding: pageContentPadding(
                          context,
                          top: keyboardOpen ? 4 : 10,
                        ).copyWith(bottom: keyboardOpen ? 4 : 18),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _inputController,
                                minLines: 1,
                                maxLines: keyboardOpen ? 2 : (compact ? 4 : 6),
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => _send(),
                                decoration: const InputDecoration(
                                  hintText: '描述操作…',
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton.icon(
                              onPressed: _sending ? _stop : _send,
                              icon: Icon(
                                _sending ? Icons.stop : Icons.send,
                                size: 16,
                              ),
                              label: Text(_sending ? '停止' : '发送'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _keyWarning() {
    return Padding(
      padding: pageContentPadding(context, top: 0).copyWith(bottom: 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: hampanelSurfaceAlt,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: hampanelWarning, width: 2),
        ),
        child: Row(
          children: [
            Icon(Icons.key_off_outlined, size: 18, color: hampanelWarning),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _keychainError ??
                    '尚未保存 API Key。密钥保存在本机安全存储中（桌面使用系统钥匙串），不会写入配置文件。',
                style: const TextStyle(fontSize: 12, height: 1.4),
              ),
            ),
            TextButton(onPressed: _openConfig, child: const Text('配置')),
          ],
        ),
      ),
    );
  }

  void _openConversationPicker() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: hampanelSurface,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SizedBox(
          height: 460,
          child: SafeArea(
            child: _conversationList(
              onPicked: () => Navigator.of(sheetContext).pop(),
              onChanged: () => setSheetState(() {}),
            ),
          ),
        ),
      ),
    );
  }

  Widget _conversationList({VoidCallback? onPicked, VoidCallback? onChanged}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 8, 6),
          child: Row(
            children: [
              Text(
                '对话',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: hampanelMuted,
                  letterSpacing: 0.6,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '新对话',
                onPressed: () {
                  _startConversation();
                  onPicked?.call();
                },
                icon: const Icon(Icons.add, size: 16),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            itemCount: _conversations.length,
            itemBuilder: (context, index) {
              final conversation = _conversations[index];
              final selected = conversation.id == _active?.id;
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Material(
                  color: selected ? hampanelSurfaceAlt : Colors.transparent,
                  borderRadius: BorderRadius.circular(2),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(2),
                    onTap: () {
                      _selectConversation(conversation.id);
                      onPicked?.call();
                    },
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 2, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  conversation.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  '${conversation.entries.length} 条消息',
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    color: hampanelMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '删除对话',
                            visualDensity: VisualDensity.compact,
                            onPressed: () async {
                              await _deleteConversation(conversation.id);
                              onChanged?.call();
                            },
                            icon: const Icon(Icons.close, size: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _bubble(ConversationEntry entry) {
    if (entry.role == 'tool') {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          children: [
            Icon(Icons.build_outlined, size: 13, color: hampanelMuted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                entry.text,
                style: monospace.copyWith(fontSize: 10.5, color: hampanelMuted),
              ),
            ),
          ],
        ),
      );
    }

    final isUser = entry.role == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 820),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isUser
              ? hampanelAccent.withValues(alpha: 0.12)
              : hampanelSurface,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: hampanelInk, width: 1.5),
        ),
        child: isUser
            ? SelectableText(
                entry.text,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: hampanelInk,
                ),
              )
            : MarkdownText(
                entry.text,
                baseStyle: TextStyle(
                  fontSize: 12.5,
                  height: 1.5,
                  color: hampanelInkSoft,
                ),
              ),
      ),
    );
  }
}

class _AiPromptCarousel extends StatefulWidget {
  const _AiPromptCarousel({required this.active});

  final bool active;

  @override
  State<_AiPromptCarousel> createState() => _AiPromptCarouselState();
}

class _AiPromptCarouselState extends State<_AiPromptCarousel> {
  static const _prompts = ['查看磁盘占用', '列出失败的服务', '查看容器状态'];
  Timer? _timer;
  int _index = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _AiPromptCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active) _syncTimer();
  }

  void _syncTimer() {
    if (!widget.active || MediaQuery.disableAnimationsOf(context)) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(const Duration(seconds: 4), (_) {
      setState(() => _index = (_index + 1) % _prompts.length);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 350),
      child: Text(
        '试试：${_prompts[_index]}',
        key: ValueKey(_index),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 12, color: hampanelMuted),
      ),
    );
  }
}
