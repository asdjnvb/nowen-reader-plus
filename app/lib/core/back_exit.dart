/// 主页返回键协调器。
///
/// 问题：主页（底部四页签壳）是一个路由，四个页签里各自有「临时状态」——
/// 书架的多选模式、搜索页的输入焦点等。以前按返回键系统直接 pop 主路由，
/// 正想撤销一个小状态结果把整个 App 退了。
///
/// 做法：各页签把自己的「还有临时状态就吃掉这次返回」的判断注册进来，
/// 壳层的 PopScope 先问一圈，谁都不消费时再走「两秒内按两次退出」。
class BackInterceptor {
  BackInterceptor._();

  static final Map<Object, bool Function()> _handlers = <Object,
      bool Function()>{};

  /// [key] 一般传 State 对象（dispose 时好精确移除）。
  /// 返回 true = 这次返回键被我消费了，不要再往下传。
  static void register(Object key, bool Function() handler) {
    _handlers[key] = handler;
  }

  static void unregister(Object key) {
    _handlers.remove(key);
  }

  static bool consume() {
    for (final handler in _handlers.values) {
      if (handler()) return true;
    }
    return false;
  }
}
