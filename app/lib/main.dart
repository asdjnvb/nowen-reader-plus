import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'core/app_config.dart';
import 'core/ui_prefs.dart';
import 'core/notice_center.dart';
import 'core/progress_sync.dart';

Future<void> main() async {
  // release 包里任何未捕获异常都打一条，方便在设备上直接看 logcat 定位
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('[NowenError] ${details.exceptionAsString()}');
  };
  await runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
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
      debugPrint('[NowenError] $error');
    },
  );
}
