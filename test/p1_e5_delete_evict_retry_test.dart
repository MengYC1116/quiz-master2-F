// P1-E5（独立评审 2026-12-01 §3）：生产删除入口的“先逐出图片缓存、
// 再删文件，失败有限重试”必须下沉到 lib，不能只留在测试侧补丁里。
// 本文件覆盖守门（FileLifecycleGuard）与孤儿清理生产入口：
//  1. deleteFileLocked：显示过的图片先逐出缓存再删；
//  2. 删失败重试后成功（模拟 Windows errno 32：前 2 次抛错）；
//  3. 重试耗尽返回 false、不抛错、文件仍在（不静默丢错：返回值 +
//     尝试次数均可观测）；
//  4. renameFileLocked（回收站移入）：先逐出缓存再改名；
//  5. 改名失败有限重试、耗尽返回 false、原文件保留；
//  6. deleteDirectoryLocked：先逐出目录内图片缓存再删目录；
//  7. 生产入口 deleteOrphanFiles：无引用切片移入回收站时同样先逐出
//     缓存（经 _moveFileToTrashLocked → renameFileLocked）。
// Linux 上文件即使被 Image.file 显示着也能直接删（无 mmap 锁），
// 故本文件验证的是“先逐出再删 + 有限重试”这一行为本身——Windows
// errno 32 的真机复现仍待 Win11（见汇报未验证项）。
//
// 注意：本文件全部用普通 test（不用 testWidgets）——图片解码与
// 文件 IO 都是真实异步，testWidgets 的 fake async 下直接 await
// 会永远等不到完成；图片进缓存不用 widget，直接 resolve
// FileImage 并等解码完成（见 [_cacheImage]）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quiz_master2/data/database.dart';
import 'package:quiz_master2/data/drift/quiz_database.dart';
import 'package:quiz_master2/data/file_lifecycle_guard.dart';

// 1×1 PNG（红点），不依赖 image 包的编码 API。
final _onePxPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

File _writePng(Directory dir, String name) {
  final f = File(p.join(dir.path, name))..createSync(recursive: true);
  f.writeAsBytesSync(_onePxPng);
  return f;
}

/// 把 [file] 解码进图片缓存（模拟“该图正被 Image.file 显示着”）。
/// 直接 resolve FileImage 并等首帧；解码失败也放行（由调用方的
/// containsKey 前置断言报出来，不在此处无限等）。
Future<void> _cacheImage(File file) async {
  final completer = Completer<void>();
  final stream = FileImage(file).resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo _, bool _) {
      if (!completer.isCompleted) completer.complete();
    },
    onError: (_, _) {
      if (!completer.isCompleted) completer.complete();
    },
  );
  stream.addListener(listener);
  try {
    await completer.future.timeout(const Duration(seconds: 30));
  } finally {
    stream.removeListener(listener);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final guard = FileLifecycleGuard.instance;

  tearDown(() {
    // 注入钩子只在本文件用例里设，用完即清，不污染其它测试文件。
    guard.debugDeleteAttemptForTest = null;
  });

  group('P1-E5 deleteFileLocked', () {
    test('显示过的图片：先逐出图片缓存再删文件', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-evict-delete-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final file = _writePng(tmp, 'slices/q1.png');
      await _cacheImage(file);
      expect(
        imageCache.containsKey(FileImage(file)),
        isTrue,
        reason: '前置条件：图片须已进缓存，否则逐出无从验证',
      );

      final ok = await guard.deleteFile(file);

      expect(ok, isTrue);
      expect(file.existsSync(), isFalse);
      expect(
        imageCache.containsKey(FileImage(file)),
        isFalse,
        reason: '删文件前须已逐出缓存',
      );
    });

    test('删失败重试后成功：前 2 次抛错，第 3 次成功', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-retry-ok-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final file = _writePng(tmp, 'slices/q1.png');
      var attempts = 0;
      guard.debugDeleteAttemptForTest = (f) async {
        attempts++;
        if (attempts <= 2) {
          // 模拟 Windows errno 32：文件被句柄占着，删失败。
          throw const FileSystemException('模拟 errno 32：文件被占用');
        }
        await f.delete();
      };

      final ok = await guard.deleteFile(file);

      expect(ok, isTrue);
      expect(attempts, 3);
      expect(file.existsSync(), isFalse);
    });

    test('重试耗尽：返回 false、不抛错、文件仍在', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-retry-out-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final file = _writePng(tmp, 'slices/q1.png');
      var attempts = 0;
      guard.debugDeleteAttemptForTest = (_) async {
        attempts++;
        throw const FileSystemException('模拟 errno 32：文件一直被占用');
      };

      final ok = await guard.deleteFile(file);

      expect(ok, isFalse);
      expect(attempts, FileLifecycleGuard.deleteMaxAttempts);
      expect(file.existsSync(), isTrue, reason: '删不掉的文件必须留着');
    });

    test('不存在的文件：返回 false，不重试、不抛错', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-missing-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final file = File(p.join(tmp.path, 'slices/gone.png'));
      var attempts = 0;
      guard.debugDeleteAttemptForTest = (_) async {
        attempts++;
      };

      expect(await guard.deleteFile(file), isFalse);
      expect(attempts, 0);
    });
  });

  group('P1-E5 renameFileLocked（回收站移入）', () {
    test('显示过的图片：先逐出缓存再改名', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-evict-rename-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final file = _writePng(tmp, 'slices/q1.png');
      await _cacheImage(file);
      expect(imageCache.containsKey(FileImage(file)), isTrue);
      final dest = p.join(tmp.path, '.trash', 'q1.png');
      await Directory(p.join(tmp.path, '.trash')).create();

      final ok = await guard.withLock(
        () => guard.renameFileLocked(file, dest),
      );

      expect(ok, isTrue);
      expect(file.existsSync(), isFalse);
      expect(File(dest).existsSync(), isTrue);
      expect(imageCache.containsKey(FileImage(file)), isFalse);
    });

    test('改名失败有限重试、耗尽返回 false、原文件保留', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-rename-out-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final file = _writePng(tmp, 'slices/q1.png');
      // 目标目录不存在：每次改名都抛错，走满 5 次重试后返回 false。
      final dest = p.join(tmp.path, 'no-such-dir', 'q1.png');

      final ok = await guard.withLock(
        () => guard.renameFileLocked(file, dest),
      );

      expect(ok, isFalse);
      expect(file.existsSync(), isTrue);
      expect(File(dest).existsSync(), isFalse);
    });
  });

  group('P1-E5 deleteDirectoryLocked', () {
    test('目录内显示过的图片：先逐出缓存再删目录', () async {
      final tmp =
          await Directory.systemTemp.createTemp('p1-e5-evict-dir-');
      addTearDown(() async {
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
      final dir = Directory(p.join(tmp.path, 'imports', 'task1'));
      final file = _writePng(dir, 'page-001.png');
      await _cacheImage(file);
      expect(imageCache.containsKey(FileImage(file)), isTrue);

      await guard.deleteDirectory(dir);

      expect(dir.existsSync(), isFalse);
      expect(imageCache.containsKey(FileImage(file)), isFalse);
    });
  });

  group('P1-E5 生产入口 deleteOrphanFiles', () {
    late Directory tmp;
    late QuizDatabase db;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('p1-e5-orphan-');
      AppDatabase.testDataDirectory = tmp.path;
      db = await AppDatabase.openForTest();
      addTearDown(() async {
        await AppDatabase.resetForTest();
        try {
          await db.close();
        } catch (_) {}
        try {
          await tmp.delete(recursive: true);
        } catch (_) {}
      });
    });

    test('无引用切片移入回收站：先逐出缓存，文件离场进 .trash', () async {
      final file = _writePng(tmp, 'slices/orphan.png');
      await _cacheImage(file);
      expect(imageCache.containsKey(FileImage(file)), isTrue);

      final result = await AppDatabase.deleteOrphanFiles(
        ['slices/orphan.png'],
        dataDir: tmp.path,
        db: db,
      );

      expect(result.deletedCount, 1);
      expect(result.skippedReferencedCount, 0);
      expect(file.existsSync(), isFalse);
      expect(imageCache.containsKey(FileImage(file)), isFalse);
      final trashDir = Directory(p.join(tmp.path, '.trash'));
      expect(trashDir.existsSync(), isTrue);
      expect(
        trashDir.listSync().whereType<File>().any(
              (f) => f.path.endsWith('orphan.png'),
            ),
        isTrue,
      );
    });
  });
}
