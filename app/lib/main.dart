import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/app_config.dart';
import 'core/app_log.dart';
import 'core/notice_center.dart';
import 'core/progress_sync.dart';
import 'core/ui_prefs.dart';

Future<void> main() async {
  // release 包里任何未捕获异常都记一条：既写 logcat 也落盘到私有目录，
  // 真机出问题时不连电脑也能在「设置 → 诊断日志」里看到。
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    logError('FlutterError', details.exceptionAsString(), details.stack);
  };
  await runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      await AppLog.init();
      ui.PlatformDispatcher.instance.onError = (error, stack) {
        logError('Platform', error, stack);
        return false;
      };
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.portraitUp,
      ]);
      final config = await AppConfig.load();
      await UiPrefs.load();
      await NoticeCenter.load();
      await ProgressSync.instance.load();
      runApp(NowenReaderApp(config: config));
    },
    (error, stack) {
      logError('Zone', error, stack);
    },
  );
}
