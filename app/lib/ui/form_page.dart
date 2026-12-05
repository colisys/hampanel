import 'package:material_ui/material_ui.dart';

import 'layout.dart';
import 'remote_picker.dart';

/// Opens an editor in the normal navigation stack rather than above it.
Future<T?> pushFormPage<T>(BuildContext context, WidgetBuilder builder) async {
  final navigator = Navigator.of(context);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final route = MaterialPageRoute<T>(
    builder: (context) => themes.wrap(Builder(builder: builder)),
  );
  final result = await navigator.push(route);
  // Some callers own controllers. Keep them alive through the exit animation.
  await route.completed;
  return result;
}

/// The shared layout for create/edit routes. Leave [scrollable] off when the
/// child needs a bounded height (such as a code editor or a list).
class FormPage extends StatelessWidget {
  const FormPage({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.scrollable = true,
    this.maxWidth = 760,
    this.busy = false,
  });

  final Widget title;
  final Widget child;
  final List<Widget> actions;
  final bool scrollable;
  final double maxWidth;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final padding = pageContentPadding(context, top: 16);
    final compact = MediaQuery.sizeOf(context).width < kCompactBreakpoint;
    final content = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: SizedBox(width: double.infinity, child: child),
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: title, automaticallyImplyLeading: !busy),
        body: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: scrollable
                    ? SingleChildScrollView(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: padding,
                        child: Center(child: content),
                      )
                    : Padding(
                        padding: padding,
                        child: Center(child: content),
                      ),
              ),
              if (actions.isNotEmpty) ...[
                const Divider(height: 1),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    padding.left,
                    8,
                    padding.right,
                    8,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxWidth),
                      child: SizedBox(
                        width: double.infinity,
                        child: compact && actions.length <= 2
                            ? Row(
                                children: [
                                  for (var i = 0; i < actions.length; i++) ...[
                                    if (i > 0) const SizedBox(width: 10),
                                    Expanded(child: _touchTarget(actions[i])),
                                  ],
                                ],
                              )
                            : OverflowBar(
                                alignment: MainAxisAlignment.end,
                                overflowAlignment: OverflowBarAlignment.end,
                                spacing: 10,
                                overflowSpacing: 6,
                                children: [
                                  for (final action in actions)
                                    _touchTarget(action),
                                ],
                              ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static Widget _touchTarget(Widget child) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: child,
  );
}

Future<String?> textInputPage(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  bool multiline = false,
  String confirmLabel = '确定',
}) => _singleFieldPage(
  context,
  title: title,
  initial: initial,
  confirmLabel: confirmLabel,
  field: (controller, submit) => TextField(
    controller: controller,
    minLines: multiline ? 4 : 1,
    maxLines: multiline ? 12 : 1,
    onSubmitted: multiline ? null : (_) => submit(),
    decoration: InputDecoration(labelText: label),
  ),
);

Future<String?> pathInputPage(
  BuildContext context, {
  required String title,
  required String label,
  required RemotePickerSource source,
  String initial = '',
  String confirmLabel = '确定',
  bool allowFiles = false,
}) => _singleFieldPage(
  context,
  title: title,
  initial: initial,
  confirmLabel: confirmLabel,
  field: (controller, _) => RemotePathField(
    source: source,
    controller: controller,
    label: label,
    allowFiles: allowFiles,
  ),
);

Future<String?> _singleFieldPage(
  BuildContext context, {
  required String title,
  required String initial,
  required String confirmLabel,
  required Widget Function(TextEditingController, VoidCallback) field,
}) async {
  final controller = TextEditingController(text: initial);
  try {
    return await pushFormPage<String>(context, (context) {
      void submit() => Navigator.of(context).pop(controller.text);
      return FormPage(
        title: Text(title),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(onPressed: submit, child: Text(confirmLabel)),
        ],
        child: field(controller, submit),
      );
    });
  } finally {
    controller.dispose();
  }
}
