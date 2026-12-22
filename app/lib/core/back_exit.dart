/// 主页返回键协调器。
///
/// 问题：主页（底部四页签壳）是一个路由，四个页签里各自有「临时状态」——
/// 书架的多选模式、目录分类下钻、搜索页的输入焦点等。以前按返回键系统
/// 直接 pop 主路由，正想撤销一个小状态结果把整个 App 退了。
///
/// 做法：各页签把自己的「还有临时状态就吃掉这次返回」的判断注册进来，
/// 壳层的 PopScope 先问一圈，谁都不消费时再走「两秒内按两次退出」。
///
/// 关键：四个页签常驻在同一条路由的 IndexedStack 里，页面切走后 State
/// 不会销毁。所以每个处理函数必须带**作用域**（当前页签下标），
/// 否则在搜索页按返回会被后台的首页悄悄消费掉——看起来就像返回键没反应。
class BackInterceptor {
  BackInterceptor._();

  static final Map<Object, _Binding> _bindings = <Object, _Binding>{};

  /// 当前激活的作用域（HomeShell 的页签下标）。null = 不在主壳里
  static Object? _activeScope;

  /// [key] 一般传 State 对象（dispose 时好精确移除）。
  /// [scope] 为 null 表示全局生效；传了 scope 的只有激活时才会被询问。
  /// 返回 true = 这次返回键被我消费了，不要再往下传。
  static void register(Object key, bool Function() handler, {Object? scope}) {
    _bindings[key] = _Binding(handler, scope);
  }

  static void unregister(Object key) {
    _bindings.remove(key);
  }

  /// HomeShell 切页签时同步，只让当前页签的处理器有机会消费返回键
  static void setActiveScope(Object? scope) {
    _activeScope = scope;
  }

  static bool consume() {
    for (final b in _bindings.values) {
      if (b.scope != null && b.scope != _activeScope) continue;
      if (b.handler()) return true;
    }
    return false;
  }
}

class _Binding {
  const _Binding(this.handler, this.scope);

  final bool Function() handler;
  final Object? scope;
}
