// ARCH-PLAN-B 第 2 阶段：Win11 真机完整恢复验证（B2 遗留项）。
//
// 在 Win11 上跑真实仓库代码，不模拟协议逻辑：
// - 真实 RestoreJournalStore.updateStage / writeInitial / locateAndRecover
//  （Windows 分支走 FFI ReplaceFileW；Linux 分支走 rename(2)）；
// - 真实 fsyncParentDir（Windows 分支 GENERIC_READ|GENERIC_WRITE）；
// - 真实 importBackupZipInto（五步恢复）与 performStartupRestoreIfNeeded
//   （_openDb 启动钩子，三分支回滚 + 快照恢复库文件）。
// 只用临时目录，不碰真实演示库。
//
// 每项把 “[n/8] …: PASS/FAIL — 证据” 写进环境变量 B2_VERIFY_RESULT
// 指定的结果文件（run-b2-verify.bat 设定；未设定时只打印）。
// [1/8]（现有恢复测试套件）与 [7/8]（killtest）由 bat / worker 另行完成，
// 不在本文件里。
//
// 用法（Win11，仓库根目录）：
//   flutter test --concurrency=1 test/b2_win11_restore_verify_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quiz_master2/data/database.dart';
import 'package:quiz_master2/data/drift/quiz_database.dart';
import 'package:quiz_master2/data/journal_ffi.dart';
import 'package:quiz_master2/data/restore_journal.dart';

// ---------------------------------------------------------------------------
// 结果记录 + 通用 helper（写法与 b2_restore_flow_test.dart 同口径）
// ---------------------------------------------------------------------------

void _record(String line) {
  stdout.writeln(line);
  final out = Platform.environment['B2_VERIFY_RESULT'];
  if (out != null && out.isNotEmpty) {
    File(out).writeAsStringSync('$line\n', mode: FileMode.append);
  }
}

Future<Directory> _tempDir(String prefix) =>
    Directory.systemTemp.createTemp(prefix);

RestoreJournal _journal(
  Directory dir, {
  required String taskId,
  required RestoreStage stage,
}) => RestoreJournal(
  taskId: taskId,
  rollbackDir: p.join(dir.path, 'imports-rollback', taskId),
  stagingDir: p.join(dir.path, 'restore-staging', taskId),
  snapshotPath: p.join(dir.path, '.restore-snapshot-$taskId.db'),
  stage: stage,
  status: RestoreStatus.inProgress,
);

Future<void> _seedSubject(QuizDatabase db, String id, String name) async {
  await db.customInsert(
    'INSERT INTO subjects (id, name, color, cover_style, cover_color) '
    'VALUES (?, ?, ?, ?, ?)',
    variables: [
      Variable.withString(id),
      Variable.withString(name),
      Variable.withInt(0xFF2E7CF6),
      Variable.withString('plain'),
      Variable.withString('blue'),
    ],
  );
}

Future<void> _seedQuestion(
  QuizDatabase db, {
  required String id,
  required String title,
  String slicePath = 'slices/q1.png',
  String sourcePath = 'imports/task-1/original.jpg',
}) async {
  await db.customInsert(
    'INSERT INTO questions (id, title, subject_id, folder_ids, '
    'knowledge_ids, error_types, custom_error_types, tags, created_at, '
    'slice_kind, slice_text, source_path, source_kind, source_page, '
    'page_image_path, slice_path, is_demo) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
    variables: [
      Variable.withString(id),
      Variable.withString(title),
      Variable.withString('math'),
      Variable.withString('[]'),
      Variable.withString('[]'),
      Variable.withString('[]'),
      Variable.withString('[]'),
      Variable.withString('[]'),
      Variable.withInt(1700000000000),
      Variable.withString('material'),
      Variable.withString(''),
      Variable(sourcePath),
      Variable.withString('image'),
      Variable.withInt(1),
      Variable(sourcePath),
      Variable(slicePath),
      Variable.withInt(0),
    ],
  );
}

Future<File> _writeDataFile(
  Directory dataDir,
  String rel,
  List<int> bytes,
) async {
  final f = File(p.join(dataDir.path, rel));
  await f.parent.create(recursive: true);
  return f.writeAsBytes(bytes);
}

/// 旧状态：文件库（dataDir/quiz-master2.db）+ q-old（“旧题”）+
/// slices/q1.png=[1,1,1] + imports/task-1/original.jpg=[2,2,2]。
Future<({Directory dir, QuizDatabase db, String dbPath})>
_makeOldState() async {
  final dir = await _tempDir('b2-win11-old-');
  final dbPath = p.join(dir.path, 'quiz-master2.db');
  final db = await AppDatabase.openForTest(path: dbPath);
  await _seedSubject(db, 'math', '数学');
  await _seedQuestion(db, id: 'q-old', title: '旧题');
  await _writeDataFile(dir, 'slices/q1.png', [1, 1, 1]);
  await _writeDataFile(dir, 'imports/task-1/original.jpg', [2, 2, 2]);
  return (dir: dir, db: db, dbPath: dbPath);
}

/// 新备份 zip：另一份临时库里的 q-new（“新题”）+ 新文件
/// slices/q1.png=[9,9,9] + imports/task-1/original.jpg=[8,8,8]。
Future<List<int>> _makeNewZip() async {
  final dir2 = await _tempDir('b2-win11-new-');
  try {
    final db2 = await AppDatabase.openForTest(
      path: p.join(dir2.path, 'quiz-master2.db'),
    );
    try {
      await _seedSubject(db2, 'math', '数学');
      await _seedQuestion(db2, id: 'q-new', title: '新题');
      await _writeDataFile(dir2, 'slices/q1.png', [9, 9, 9]);
      await _writeDataFile(dir2, 'imports/task-1/original.jpg', [8, 8, 8]);
      return await AppDatabase.exportBackupZipFrom(db2, dataDir: dir2.path);
    } finally {
      await db2.close();
    }
  } finally {
    try {
      await dir2.delete(recursive: true);
    } catch (_) {}
  }
}

/// 另一份只有 q-new 的库文件字节（供 DATABASE_RESTORING 崩溃现场：
/// 写库阶段已把库文件换成新库、随后崩溃）。
Future<List<int>> _makeNewDbBytes() async {
  final dir2 = await _tempDir('b2-win11-newdb-');
  try {
    final dbPath = p.join(dir2.path, 'quiz-master2.db');
    final db2 = await AppDatabase.openForTest(path: dbPath);
    try {
      await _seedSubject(db2, 'math', '数学');
      await _seedQuestion(db2, id: 'q-new', title: '新题');
      return await File(dbPath).readAsBytes();
    } finally {
      await db2.close();
    }
  } finally {
    try {
      await dir2.delete(recursive: true);
    } catch (_) {}
  }
}

Future<Map<String, String>> _questionTitles(QuizDatabase db) async {
  final rows = await db.customSelect('SELECT id, title FROM questions').get();
  return {
    for (final r in rows) r.data['id'] as String: r.data['title'] as String,
  };
}

List<int>? _readBytes(Directory dir, String rel) {
  final f = File(p.join(dir.path, rel));
  if (!f.existsSync()) return null;
  return f.readAsBytesSync();
}

/// 本次恢复的残留材料（日志三处 + staging / rollback / 快照 + 库 .bak）。
/// 成功或回滚完成后应为空。
List<String> _leftoverRestoreMaterials(Directory dir) {
  final found = <String>[];
  for (final name in [
    'restore-journal.json',
    'restore-journal.json.bak',
    'restore-journal.json.tmp',
    'quiz-master2.db.bak',
  ]) {
    if (File(p.join(dir.path, name)).existsSync()) found.add(name);
  }
  for (final name in ['restore-staging', 'imports-rollback']) {
    if (Directory(p.join(dir.path, name)).existsSync()) found.add(name);
  }
  for (final e in dir.listSync()) {
    if (e is File && p.basename(e.path).startsWith('.restore-snapshot-')) {
      found.add(p.basename(e.path));
    }
  }
  return found;
}

/// 走真实启动链（_openDb：删老库 → 启动恢复钩子 → 开库）。
Future<QuizDatabase> _runStartup(String dirPath) async {
  await AppDatabase.resetForTest();
  AppDatabase.testDataDirectory = dirPath;
  return AppDatabase.instance.db;
}

/// 手动摆出“切换中途崩溃”的磁盘现场（FILES_SWITCHING：快照是旧库拷贝；
/// 原文件已移到 rollback 目录；正式位置是新文件；staging 有残留；
/// 日志停在 FILES_SWITCHING）。不跑真杀进程，摆现场后走真实启动钩子。
Future<void> _stageFilesSwitchingCrash(
  Directory dir,
  String dbPath, {
  required String taskId,
}) async {
  final snapshotPath = p.join(dir.path, '.restore-snapshot-$taskId.db');
  await File(dbPath).copy(snapshotPath);
  final rollbackDir = Directory(p.join(dir.path, 'imports-rollback', taskId));
  for (final rel in ['slices/q1.png', 'imports/task-1/original.jpg']) {
    final formal = File(p.join(dir.path, rel));
    final backup = File(p.join(rollbackDir.path, rel));
    await backup.parent.create(recursive: true);
    await formal.rename(backup.path);
  }
  await File(p.join(rollbackDir.path, 'manifest.json')).writeAsString(
    jsonEncode({
      'version': 1,
      'files': [
        {'rel': 'slices/q1.png', 'hadOriginal': true},
        {'rel': 'imports/task-1/original.jpg', 'hadOriginal': true},
      ],
    }),
    flush: true,
  );
  await _writeDataFile(dir, 'slices/q1.png', [9, 9, 9]);
  await _writeDataFile(dir, 'imports/task-1/original.jpg', [8, 8, 8]);
  await _writeDataFile(
    dir,
    p.join('restore-staging', taskId, 'slices', 'q1.png'),
    [9, 9, 9],
  );
  final store = RestoreJournalStore(dataDir: dir);
  await store.writeInitial(
    _journal(dir, taskId: taskId, stage: RestoreStage.filesSwitching),
  );
}

/// 手动摆出“写库阶段崩溃”的磁盘现场（DATABASE_RESTORING：文件已切换、
/// 库文件已被新库换掉、快照是旧库拷贝、日志停在 DATABASE_RESTORING）。
/// 启动钩子必须用快照把库文件换回旧库（真实 atomicReplaceFile：Windows
/// 走 ReplaceFileW，目标已存在；Linux 走 rename）。
Future<void> _stageDatabaseRestoringCrash(
  Directory dir,
  String dbPath, {
  required String taskId,
  required List<int> newDbBytes,
}) async {
  final snapshotPath = p.join(dir.path, '.restore-snapshot-$taskId.db');
  await File(dbPath).copy(snapshotPath);
  final rollbackDir = Directory(p.join(dir.path, 'imports-rollback', taskId));
  for (final rel in ['slices/q1.png', 'imports/task-1/original.jpg']) {
    final formal = File(p.join(dir.path, rel));
    final backup = File(p.join(rollbackDir.path, rel));
    await backup.parent.create(recursive: true);
    await formal.rename(backup.path);
  }
  await File(p.join(rollbackDir.path, 'manifest.json')).writeAsString(
    jsonEncode({
      'version': 1,
      'files': [
        {'rel': 'slices/q1.png', 'hadOriginal': true},
        {'rel': 'imports/task-1/original.jpg', 'hadOriginal': true},
      ],
    }),
    flush: true,
  );
  await _writeDataFile(dir, 'slices/q1.png', [9, 9, 9]);
  await _writeDataFile(dir, 'imports/task-1/original.jpg', [8, 8, 8]);
  // 写库阶段已把库文件换成新库（新库里是 q-new），随后崩溃。
  await File(dbPath).writeAsBytes(newDbBytes);
  await _writeDataFile(
    dir,
    p.join('restore-staging', taskId, 'slices', 'q1.png'),
    [9, 9, 9],
  );
  final store = RestoreJournalStore(dataDir: dir);
  await store.writeInitial(
    _journal(dir, taskId: taskId, stage: RestoreStage.databaseRestoring),
  );
}

// ---------------------------------------------------------------------------
// 注入用 fake：按调用顺序返回错误码；可选择先把 tmp 写坏
// （模拟“替换调用前 tmp 被撕坏”的磁盘状态，B-NEW-17 分派只看磁盘实际状态）
// ---------------------------------------------------------------------------

class _FakeReplace {
  _FakeReplace(this.codes, {this.corruptTmpOnCall = const {}});

  final List<int> codes;

  /// 在第几次调用（从 0 计）时先把 replacement（tmp）写坏再返回错误码。
  final Set<int> corruptTmpOnCall;

  var calls = 0;

  Future<int> call({
    required String target,
    required String replacement,
    required String backup,
  }) async {
    final index = calls;
    calls++;
    if (corruptTmpOnCall.contains(index)) {
      await File(replacement).writeAsString('garbage {{{ not json');
    }
    final code = index < codes.length ? codes[index] : 0;
    if (code == 0) {
      // 模拟一次“真实成功”的替换：临时文件确实安装为正式日志
      // （ReplaceFileW 成功时 tmp 移进正式位置；Linux rename 同理）。
      // 只返回 0 但什么都不做，会触发 updateStage 末尾的 checksum
      // 防线（正式仍是旧版），那是另一个已有测试覆盖的场景。
      final tmp = File(replacement);
      if (await tmp.exists()) await tmp.rename(target);
    }
    return code;
  }
}

void main() {
  test('[2/8] ReplaceFileW 成功路径（真实 updateStage）+ 首次创建', () async {
    final evidence = <String>[];
    var ok = true;
    void check(bool cond, String msg) {
      evidence.add('${cond ? 'ok' : 'BAD'} $msg');
      if (!cond) ok = false;
    }

    final dir = await _tempDir('b2-win11-replace-');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
    final store = RestoreJournalStore(dataDir: dir);
    final v1 = _journal(dir, taskId: 'replace-1', stage: RestoreStage.preparing);
    // 首次创建：正式日志不存在 → writeInitial 用同卷 rename 安装（不用 ReplaceFileW）。
    final created = await store.writeInitial(v1);
    check(created.stage == RestoreStage.preparing, '首次创建后正式日志为 PREPARING');
    check(!store.tmpFile.existsSync(), '首次创建后 tmp 消失');
    check(!store.backupFile.existsSync(), '首次创建不产生 .bak');
    // 第一次更新：PREPARING → SNAPSHOT_READY（真实 atomicReplaceFile）。
    final v2 = await store.updateStage(
      v1.copyWith(stage: RestoreStage.snapshotReady),
    );
    check(v2.stage == RestoreStage.snapshotReady, '第一次更新后正式日志为 SNAPSHOT_READY');
    check(v2.checksum == _journal(dir, taskId: 'replace-1', stage: RestoreStage.snapshotReady).checksum,
        '正式日志 checksum 与本次写入一致（防“错误码 0 但文件没动”）');
    check(!store.tmpFile.existsSync(), '更新后 tmp 消失');
    if (Platform.isWindows) {
      check(store.backupFile.existsSync(), 'Windows：更新后 .bak 存在');
      if (store.backupFile.existsSync()) {
        final bak = await store.validateFile(store.backupFile);
        check(bak.stage == RestoreStage.preparing, 'Windows：.bak 里是完整旧版 PREPARING');
      }
    } else {
      check(!store.backupFile.existsSync(), 'Linux：rename 替换不产生 .bak（预期）');
    }
    // 第二次更新：SNAPSHOT_READY → FILES_SWITCHING。
    final v3 = await store.updateStage(
      v2.copyWith(stage: RestoreStage.filesSwitching),
    );
    check(v3.stage == RestoreStage.filesSwitching, '第二次更新后正式日志为 FILES_SWITCHING');
    if (Platform.isWindows && store.backupFile.existsSync()) {
      final bak = await store.validateFile(store.backupFile);
      check(bak.stage == RestoreStage.snapshotReady, 'Windows：第二次更新后 .bak 里是完整旧版 SNAPSHOT_READY');
    }

    _record('[2/8] ReplaceFileW 成功路径: ${ok ? 'PASS' : 'FAIL'} — ${evidence.join('；')}');
    expect(ok, isTrue);
  });

  test('[3/8] 三状态分派（注入 fake + 真实磁盘布局）', () async {
    // 注意：错误码以修正后的常量为准（GPT 关口审 P1 结论，微软 WinError.h）：
    //   1175 = ERROR_UNABLE_TO_REMOVE_REPLACED（正式日志删不掉）
    //   1176 = ERROR_UNABLE_TO_MOVE_REPLACEMENT（替换文件移不过去，正式日志保留原名）
    //   1177 = ERROR_UNABLE_TO_MOVE_REPLACEMENT_2（替换文件移不过去，正式日志已在备份位置）
    //   1178 = ERROR_JOURNAL_DELETE_IN_PROGRESS，根本不是 ReplaceFileW 的状态，
    //   不得再当成第三种状态。分派只看磁盘实际状态，不看错误码（B-NEW-17）。
    // 布局命名同步修正：L-1175 / L-1176 / L-1177 / L-1175b / L-1177b。
    final evidence = <String>[];
    var ok = true;
    void check(bool cond, String msg) {
      evidence.add('${cond ? 'ok' : 'BAD'} $msg');
      if (!cond) ok = false;
    }

    Future<Directory> freshDir(String tag) async {
      final d = await _tempDir('b2-win11-3state-$tag-');
      addTearDown(() async {
        try {
          await d.delete(recursive: true);
        } catch (_) {}
      });
      return d;
    }

    // L-1175：正式 v1 + 临时 v2，fake 先报 1175、重试报 0 → 更新成功。
    {
      final dir = await freshDir('l1175');
      final store = RestoreJournalStore(dataDir: dir);
      final v1 = _journal(dir, taskId: 's3-1175', stage: RestoreStage.preparing);
      await store.writeInitial(v1);
      final fake = _FakeReplace([1175, 0]);
      final storeWithFake = RestoreJournalStore(
        dataDir: dir,
        replaceFile: fake.call,
      );
      final v2 = await storeWithFake.updateStage(
        v1.copyWith(stage: RestoreStage.snapshotReady),
      );
      check(v2.stage == RestoreStage.snapshotReady, 'L-1175：重试后正式日志为新版 SNAPSHOT_READY');
      check(fake.calls == 2, 'L-1175：确实重试了一次（共调 2 次）');
    }
    // L-1176：正式 v1 + 临时 v2，fake 先报 1176、重试报 0 → 更新成功。
    {
      final dir = await freshDir('l1176');
      final store = RestoreJournalStore(dataDir: dir);
      final v1 = _journal(dir, taskId: 's3-1176', stage: RestoreStage.preparing);
      await store.writeInitial(v1);
      final fake = _FakeReplace([1176, 0]);
      final storeWithFake = RestoreJournalStore(
        dataDir: dir,
        replaceFile: fake.call,
      );
      final v2 = await storeWithFake.updateStage(
        v1.copyWith(stage: RestoreStage.snapshotReady),
      );
      check(v2.stage == RestoreStage.snapshotReady, 'L-1176：重试后正式日志为新版 SNAPSHOT_READY');
      check(fake.calls == 2, 'L-1176：确实重试了一次（共调 2 次）');
    }
    // L-1177：正式缺失 + 备份 v1 + 临时 v2，fake 报 1177 → 从临时安装。
    {
      final dir = await freshDir('l1177');
      final store = RestoreJournalStore(dataDir: dir);
      final v1 = _journal(dir, taskId: 's3-1177', stage: RestoreStage.preparing);
      await store.writeInitial(v1);
      // 摆出“正式缺失、备份是旧版”的布局（模拟一次已完成的 ReplaceFileW 留下的 .bak）。
      await store.backupFile.writeAsString(
        (await store.validateFile(store.formalFile)).toCanonicalJson(),
        flush: true,
      );
      await store.formalFile.delete();
      final fake = _FakeReplace([1177]);
      final storeWithFake = RestoreJournalStore(
        dataDir: dir,
        replaceFile: fake.call,
      );
      final v2 = await storeWithFake.updateStage(
        v1.copyWith(stage: RestoreStage.snapshotReady),
      );
      check(v2.stage == RestoreStage.snapshotReady, 'L-1177：正式缺失时从临时安装为新版 SNAPSHOT_READY');
      check(store.backupFile.existsSync(), 'L-1177：备份位置的旧日志保留');
    }
    // L-1177b：正式缺失 + 备份 v1 + 临时被撕坏，fake 报 1177 →
    //    丢弃临时、从备份恢复原日志、本次更新中止（抛 JournalUpdateException）。
    {
      final dir = await freshDir('l1177b');
      final store = RestoreJournalStore(dataDir: dir);
      final v1 = _journal(dir, taskId: 's3-1177b', stage: RestoreStage.preparing);
      await store.writeInitial(v1);
      await store.backupFile.writeAsString(
        (await store.validateFile(store.formalFile)).toCanonicalJson(),
        flush: true,
      );
      await store.formalFile.delete();
      final fake = _FakeReplace([1177], corruptTmpOnCall: {0});
      final storeWithFake = RestoreJournalStore(
        dataDir: dir,
        replaceFile: fake.call,
      );
      var threw = false;
      try {
        await storeWithFake.updateStage(
          v1.copyWith(stage: RestoreStage.snapshotReady),
        );
      } on JournalUpdateException {
        threw = true;
      }
      check(threw, 'L-1177b：本次更新中止，抛 JournalUpdateException');
      final formal = await store.validateFile(store.formalFile);
      check(formal.stage == RestoreStage.preparing, 'L-1177b：正式日志已从备份恢复为旧版 PREPARING');
      check(!store.tmpFile.existsSync(), 'L-1177b：损坏的临时日志已丢弃');
    }
    // L-1175b：正式 v1 + 临时被撕坏，fake 报 1175 →
    //    丢弃临时、保留原日志、本次更新中止。
    {
      final dir = await freshDir('l1175b');
      final store = RestoreJournalStore(dataDir: dir);
      final v1 = _journal(dir, taskId: 's3-1175b', stage: RestoreStage.preparing);
      await store.writeInitial(v1);
      final fake = _FakeReplace([1175], corruptTmpOnCall: {0});
      final storeWithFake = RestoreJournalStore(
        dataDir: dir,
        replaceFile: fake.call,
      );
      var threw = false;
      try {
        await storeWithFake.updateStage(
          v1.copyWith(stage: RestoreStage.snapshotReady),
        );
      } on JournalUpdateException {
        threw = true;
      }
      check(threw, 'L-1175b：本次更新中止，抛 JournalUpdateException');
      final formal = await store.validateFile(store.formalFile);
      check(formal.stage == RestoreStage.preparing, 'L-1175b：正式日志仍是旧版 PREPARING');
      check(!store.tmpFile.existsSync(), 'L-1175b：损坏的临时日志已丢弃');
    }

    _record('[3/8] 三状态分派: ${ok ? 'PASS' : 'FAIL'} — ${evidence.join('；')}'
        '。真实 ReplaceFileW 的错误码见 worker locktest（[3/8 证据] 行）：'
        '1175/1176/1177 未必能靠锁文件逼出，逼不出为预期，布局分派已覆盖（方案允许“注入或模拟”）');
    expect(ok, isTrue);
  });

  test('[4/8] fsync 目录句柄（真实 fsyncParentDir）', () async {
    final evidence = <String>[];
    var ok = true;
    void check(bool cond, String msg) {
      evidence.add('${cond ? 'ok' : 'BAD'} $msg');
      if (!cond) ok = false;
    }

    final dir = await _tempDir('b2-win11-fsync-');
    addTearDown(() async {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });
    // 真实代码：Windows 用 GENERIC_READ|GENERIC_WRITE 打开目录句柄
    // （上轮只用 GENERIC_READ 会报错误 5）；Linux 用 libc fsync。
    final err = fsyncParentDir(dir);
    check(err == null, 'fsyncParentDir 返回 null（成功）${err == null ? '' : '，实际错误码=$err'}');
    evidence.add('平台=${Platform.operatingSystem}');

    _record('[4/8] fsync 目录句柄: ${ok ? 'PASS' : 'FAIL'} — ${evidence.join('；')}'
        '。只读打开的对照见 worker fsyncprobe（[4/8 证据] 行）');
    expect(ok, isTrue);
  });

  test('[5/8] 首恢复后 WAL 模式（真实完整恢复）', () async {
    final evidence = <String>[];
    var ok = true;
    void check(bool cond, String msg) {
      evidence.add('${cond ? 'ok' : 'BAD'} $msg');
      if (!cond) ok = false;
    }

    final old = await _makeOldState();
    addTearDown(() async {
      try {
        await old.db.close();
      } catch (_) {}
      await AppDatabase.resetForTest();
      try {
        await old.dir.delete(recursive: true);
      } catch (_) {}
    });
    final zip = await _makeNewZip();
    await AppDatabase.importBackupZipInto(old.db, zip, dataDir: old.dir.path);
    final titlesAfterRestore = await _questionTitles(old.db);
    check(
      titlesAfterRestore.length == 1 && titlesAfterRestore['q-new'] == '新题',
      '完整恢复后库里是新题 q-new',
    );
    check(_readBytes(old.dir, 'slices/q1.png')?.join(',') == '9,9,9',
        '完整恢复后切片文件是新内容');
    // 快照步骤会把库切到 WAL；首恢复后库文件保持 WAL 模式（B2 已知副作用）。
    final modeRows =
        await old.db.customSelect('PRAGMA journal_mode').get();
    final mode = modeRows.isEmpty ? '' : '${modeRows.first.data.values.first}';
    check(mode == 'wal', '恢复后 journal_mode=$mode（期望 wal）');
    final walFile = File('${old.dbPath}-wal');
    final shmFile = File('${old.dbPath}-shm');
    evidence.add('-wal 存在=${walFile.existsSync()}'
        '${walFile.existsSync() ? '（${walFile.lengthSync()} 字节）' : ''}，'
        '-shm 存在=${shmFile.existsSync()}');
    // 关闭再走真实启动链重开：数据仍完整，库仍可用。
    await old.db.close();
    final reopened = await _runStartup(old.dir.path);
    final titlesAfterReopen = await _questionTitles(reopened);
    check(
      titlesAfterReopen.length == 1 && titlesAfterReopen['q-new'] == '新题',
      '关闭重开后仍是新题 q-new，库可用',
    );
    final modeRows2 =
        await reopened.customSelect('PRAGMA journal_mode').get();
    final mode2 =
        modeRows2.isEmpty ? '' : '${modeRows2.first.data.values.first}';
    check(mode2 == 'wal', '重开后 journal_mode=$mode2（期望 wal，WAL 模式随库文件保持）');

    _record('[5/8] 首恢复后 WAL 模式: ${ok ? 'PASS' : 'FAIL'} — ${evidence.join('；')}');
    expect(ok, isTrue);
  });

  test('[6/8] .bak 清理（成功恢复后无残留）', () async {
    final evidence = <String>[];
    var ok = true;
    void check(bool cond, String msg) {
      evidence.add('${cond ? 'ok' : 'BAD'} $msg');
      if (!cond) ok = false;
    }

    final old = await _makeOldState();
    addTearDown(() async {
      try {
        await old.db.close();
      } catch (_) {}
      await AppDatabase.resetForTest();
      try {
        await old.dir.delete(recursive: true);
      } catch (_) {}
    });
    final zip = await _makeNewZip();
    await AppDatabase.importBackupZipInto(old.db, zip, dataDir: old.dir.path);
    final leftover = _leftoverRestoreMaterials(old.dir);
    check(leftover.isEmpty, '成功恢复后无残留（日志/.bak/快照/staging/rollback 全清）'
        '${leftover.isEmpty ? '' : '，残留=$leftover'}');
    check(!File('${old.dbPath}.bak').existsSync(), '成功恢复后 quiz-master2.db.bak 不存在');

    _record('[6/8] .bak 清理: ${ok ? 'PASS' : 'FAIL'} — ${evidence.join('；')}');
    expect(ok, isTrue);
  });

  test('[8/8] 启动恢复钩子端到端（两处崩溃现场 + 真实 _openDb）', () async {
    final evidence = <String>[];
    var ok = true;
    void check(bool cond, String msg) {
      evidence.add('${cond ? 'ok' : 'BAD'} $msg');
      if (!cond) ok = false;
    }

    // 现场一：FILES_SWITCHING 中断（文件已切换、库还是旧库）。
    {
      final old = await _makeOldState();
      addTearDown(() async {
        await AppDatabase.resetForTest();
        try {
          await old.dir.delete(recursive: true);
        } catch (_) {}
      });
      await old.db.close();
      await _stageFilesSwitchingCrash(old.dir, old.dbPath, taskId: 'hook-3');
      check(_readBytes(old.dir, 'slices/q1.png')?.join(',') == '9,9,9',
          '现场一摆好：正式位置已是新文件');
      final reopened = await _runStartup(old.dir.path);
      final titles1 = await _questionTitles(reopened);
      check(titles1.length == 1 && titles1['q-old'] == '旧题',
          '现场一：重启后库里回到旧题 q-old');
      check(_readBytes(old.dir, 'slices/q1.png')?.join(',') == '1,1,1',
          '现场一：重启后切片文件回到旧内容');
      check(_readBytes(old.dir, 'imports/task-1/original.jpg')?.join(',') ==
          '2,2,2', '现场一：重启后原图回到旧内容');
      final leftover = _leftoverRestoreMaterials(old.dir);
      check(leftover.isEmpty,
          '现场一：重启后无残留${leftover.isEmpty ? '' : '，残留=$leftover'}');
    }
    // 现场二：DATABASE_RESTORING 中断（文件已切换、库文件已被新库换掉）。
    // 启动钩子必须用快照把库文件换回旧库（真实 atomicReplaceFile：
    // Windows 走 ReplaceFileW 替换已存在目标；.bak 用后即删）。
    {
      final old = await _makeOldState();
      addTearDown(() async {
        await AppDatabase.resetForTest();
        try {
          await old.dir.delete(recursive: true);
        } catch (_) {}
      });
      await old.db.close();
      final newDbBytes = await _makeNewDbBytes();
      await _stageDatabaseRestoringCrash(
        old.dir,
        old.dbPath,
        taskId: 'hook-4',
        newDbBytes: newDbBytes,
      );
      check(_readBytes(old.dir, 'slices/q1.png')?.join(',') == '9,9,9',
          '现场二摆好：正式位置已是新文件');
      final reopened = await _runStartup(old.dir.path);
      final titles2 = await _questionTitles(reopened);
      check(titles2.length == 1 && titles2['q-old'] == '旧题',
          '现场二：重启后库里回到旧题 q-old（快照已把库文件换回）');
      check(_readBytes(old.dir, 'slices/q1.png')?.join(',') == '1,1,1',
          '现场二：重启后切片文件回到旧内容');
      check(_readBytes(old.dir, 'imports/task-1/original.jpg')?.join(',') ==
          '2,2,2', '现场二：重启后原图回到旧内容');
      final leftover = _leftoverRestoreMaterials(old.dir);
      check(leftover.isEmpty,
          '现场二：重启后无残留（含 quiz-master2.db.bak 已删）'
          '${leftover.isEmpty ? '' : '，残留=$leftover'}');
      check(!File('${old.dbPath}.bak').existsSync(),
          '现场二：quiz-master2.db.bak 已清理');
    }

    _record('[8/8] 启动恢复钩子端到端: ${ok ? 'PASS' : 'FAIL'} — ${evidence.join('；')}');
    expect(ok, isTrue);
  });
}
