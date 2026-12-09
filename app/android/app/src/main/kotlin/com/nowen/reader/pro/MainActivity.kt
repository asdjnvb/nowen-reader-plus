package com.nowen.reader.pro

import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    /// 支持从外部直接唤起某个页面：
    /// `am start -n com.nowen.reader.pro/.MainActivity -e route "/resume"`。
    /// 走 Flutter 的 initial route，go_router 按它做首次跳转（含登录态重定向）。
    override fun getInitialRoute(): String {
        val route = intent?.getStringExtra("route")
        return if (route.isNullOrBlank()) "/" else route
    }
}
