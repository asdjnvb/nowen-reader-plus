import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

/// 平板判定：最短边逻辑像素 ≥ 600dp（Android 官方 sw600dp 分界）。
///
/// 手机仍然锁定竖屏（阅读器内按自身设置放开）；平板放开横屏，
/// App 各页面随屏幕宽度自适应。
bool isTabletDevice([ui.FlutterView? view]) {
  try {
    final views = ui.PlatformDispatcher.instance.views;
    if (view == null && views.isEmpty) return false;
    final v = view ?? views.first;
    final ratio = v.devicePixelRatio <= 0 ? 1.0 : v.devicePixelRatio;
    final size = v.physicalSize / ratio;
    return math.min(size.width, size.height) >= 600;
  } catch (_) {
    return false;
  }
}

const List<DeviceOrientation> phoneOrientations = <DeviceOrientation>[
  DeviceOrientation.portraitUp,
];

const List<DeviceOrientation> tabletOrientations = <DeviceOrientation>[
  DeviceOrientation.portraitUp,
  DeviceOrientation.landscapeLeft,
  DeviceOrientation.landscapeRight,
];

/// 恢复 App 的默认方向策略：平板允许横竖屏，手机锁竖屏。
Future<void> applyAppOrientations() =>
    SystemChrome.setPreferredOrientations(
      isTabletDevice() ? tabletOrientations : phoneOrientations,
    );

/// 按可用宽度算网格列数：手机上保底 [min] 列，宽屏（平板横屏）自动加列。
int adaptiveColumns(
  double availableWidth, {
  required double minTileWidth,
  int min = 3,
  int max = 8,
}) {
  if (availableWidth <= 0) return min;
  final n = (availableWidth / minTileWidth).floor();
  if (n < min) return min;
  return n > max ? max : n;
}
