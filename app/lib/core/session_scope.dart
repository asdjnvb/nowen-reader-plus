import 'package:flutter/widgets.dart';

import 'session.dart';

/// 把 SessionController 递给子树，页面用 `SessionScope.of(context)` 取。
class SessionScope extends InheritedNotifier<SessionController> {
  const SessionScope({
    super.key,
    required SessionController controller,
    required super.child,
  }) : super(notifier: controller);

  static SessionController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SessionScope>();
    assert(scope != null, 'SessionScope 不在控件树上，检查 app.dart 是否包了它');
    return scope!.notifier!;
  }
}
