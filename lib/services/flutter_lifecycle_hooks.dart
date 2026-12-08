import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/painting.dart' show FileImage, PaintingBinding;

import '../data/file_lifecycle_guard.dart';

bool _registered = false;

/// 为 [FileLifecycleGuard] 注册 Flutter 图片缓存逐出与日志钩子（幂等）。
///
/// 保持 `lib/data/` 为纯 Dart（不引入 `dart:ui`），供独立 Dart CLI /
/// 恢复日志 worker 编译运行；Flutter 应用与测试入口调用此函数即可获得
/// P1-E5 的图片缓存逐出能力。
void registerFlutterFileLifecycleHooks() {
  if (_registered) return;
  _registered = true;
  FileLifecycleGuard.onEvictImageFiles = (List<String> imagePaths) async {
    for (final path in imagePaths) {
      try {
        await FileImage(File(path)).evict();
      } catch (_) {}
    }
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
  };
  FileLifecycleGuard.onLog = (String message) => debugPrint(message);
}
