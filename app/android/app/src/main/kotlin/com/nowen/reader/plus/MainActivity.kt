package com.nowen.reader.plus

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /// 阅读器请求接管音量键（漫画音量键翻页）时为 true
    private var volumeKeyCapture = false
    private var keysChannel: MethodChannel? = null

    /// 解析启动目标：优先显式 `route` extra，其次 `nowen://xxx` 快捷方式深链。
    private fun resolveRoute(intent: Intent?): String {
        val route = intent?.getStringExtra("route")
        if (!route.isNullOrBlank()) return route
        val data = intent?.data
        if (data != null && data.scheme == "nowen") {
            val seg = (if (!data.host.isNullOrBlank()) data.host else data.path?.trim('/')) ?: ""
            if (seg.isNotBlank()) return "/$seg"
        }
        return "/"
    }

    /// 支持从外部 / 桌面快捷方式直接唤起某个页面：
    /// `am start -n com.nowen.reader.plus/.MainActivity -e route "/resume"`。
    /// 走 Flutter 的 initial route，go_router 按它做首次跳转（含登录态重定向）。
    override fun getInitialRoute(): String = resolveRoute(intent)

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        // App 已在前台时从快捷方式点进来：把目标路由推给 Flutter 侧
        val route = resolveRoute(intent)
        if (route != "/") {
            try {
                flutterEngine?.navigationChannel?.pushRoute(route)
            } catch (_: Exception) {
                // 推路由失败不影响已打开页面
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 音量键翻页：只有阅读器打开期间才接管，退出阅读器恢复系统音量行为
        keysChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nowen/keys")
        keysChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "setCapture" -> {
                    volumeKeyCapture = call.arguments == true
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 系统能力：浏览器打开链接、发下载完成通知（不依赖额外插件）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nowen/system")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openUrl" -> {
                        val url = call.argument<String>("url")
                        if (!url.isNullOrBlank()) {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
                            } catch (_: Exception) {
                            }
                        }
                        result.success(null)
                    }
                    "notify" -> {
                        val title = call.argument<String>("title") ?: "NowenReader"
                        val body = call.argument<String>("body") ?: ""
                        postNotification(title, body)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun postNotification(title: String, body: String) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channelId = "nowen_downloads"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                nm.createNotificationChannel(
                    NotificationChannel(
                        channelId,
                        "下载与通知",
                        NotificationManager.IMPORTANCE_DEFAULT
                    )
                )
            }
            // Android 13+ 需要运行时通知权限：第一次请求，授权后下一次下载完成即可弹出
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1001)
                return
            }
            val launch = packageManager.getLaunchIntentForPackage(packageName)
                ?: Intent(this, MainActivity::class.java)
            launch.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                flags = flags or PendingIntent.FLAG_IMMUTABLE
            }
            val pi = PendingIntent.getActivity(this, 0, launch, flags)
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, channelId)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            builder.setSmallIcon(applicationInfo.icon)
                .setContentTitle(title)
                .setContentText(body)
                .setAutoCancel(true)
                .setContentIntent(pi)
            nm.notify((System.currentTimeMillis() % Int.MAX_VALUE).toInt(), builder.build())
        } catch (_: Exception) {
            // 通知失败不影响下载本身
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeKeyCapture &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            // 长按重复事件忽略，避免一次长按翻很多页
            if ((event?.repeatCount ?: 0) == 0) {
                val dir = if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) "up" else "down"
                try {
                    keysChannel?.invokeMethod("volumeKey", dir)
                } catch (_: Exception) {
                }
            }
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeKeyCapture &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }
}
