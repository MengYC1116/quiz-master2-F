// P1-C2：开库迁移/补建失败 → 应用打不开且无应用内恢复路径。
//
// 覆盖：① 迁移失败时 openAt 抛 DatabaseOpenException（不是笼统的
// StateError），原库文件一动不动，文案含“请用备份恢复，不要删库”
// 与 v8 说明（user_version 已是 8，旧版也打不开）；② 新版库（v9）
// 同款；③ 逃生口：用备份在打不开的库上恢复——原库改名隔离（不删除），
// 新库导入备份后题还在；④ 备份不对时原库原地不动、不产生隔离文件；
// ⑤ 恢复屏可达：文案/按钮齐全，重试与“选备份恢复”都能点到。
// 全部用临时目录 / 测试库，不碰真实演示库。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quiz_master2/data/database.dart';
import 'package:quiz_master2/data/drift/quiz_database.dart';
import 'package:quiz_master2/models/models.dart';
import 'package:quiz_master2/widgets/database_unopenable_screen.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

Future<Directory> _freshDir() async {
  final dir = await Directory.systemTemp.createTemp('qm2-p1c2-');
  addTearDown(() async {
    try {
      await AppDatabase.resetForTest();
    } catch (_) {}
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  });
  return dir;
}

/// 建一个健康的 v8 文件库：1 道题（q1），返回库路径。
Future<String> _healthyDbFile(Directory tmp) async {
  final dbPath = p.join(tmp.path, 'quiz-master2.db');
  final db = await AppDatabase.openAt(dbPath);
  addTearDown(() async {
    try {
      await db.close();
    } catch (_) {}
  });
  await AppDatabase.upsertQuestionInto(
    db,
    Question(
      id: 'q1',
      title: '迁移后还在的题',
      subjectId: 'math',
      createdAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    ),
  );
  await db.close();
  return dbPath;
}

/// 打坏一个 v8 库：删掉 fsrs_cards 表——下次 openAt 时 onBeforeOpen
/// 的 v7→v8 迁移找不到表即抛错（模拟迁移/补建失败）。
void _breakFsrsTable(String dbPath) {
  final raw = sqlite3.sqlite3.open(dbPath);
  try {
    raw.execute('DROP TABLE fsrs_cards');
  } finally {
    raw.close();
  }
}

/// 只读探针：库里 questions 行数（不动文件）。
int _questionCount(String dbPath) {
  final probe = sqlite3.sqlite3.open(dbPath, mode: sqlite3.OpenMode.readOnly);
  try {
    final rows = probe.select('SELECT COUNT(*) AS c FROM questions');
    return (rows.first['c'] as num).toInt();
  } finally {
    probe.close();
  }
}

void main() {
  group('P1-C2 迁移失败打不开', () {
    test('迁移失败抛 DatabaseOpenException，原库不动，文案含备份恢复指引', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      _breakFsrsTable(dbPath);

      Object? caught;
      try {
        await AppDatabase.openAt(dbPath);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<DatabaseOpenException>());
      final err = caught as DatabaseOpenException;
      expect(err.dbPath, dbPath);
      expect(err.detectedVersion, 8);
      expect(err.message, contains('请用备份恢复'));
      expect(err.message, contains('不要删除数据库文件'));
      expect(err.message, contains('v8'));
      expect(err.message, contains('旧版应用也打不开'));
      // 原库文件还在，题还在——绝不删库、绝不静默重建。
      expect(File(dbPath).existsSync(), isTrue);
      expect(_questionCount(dbPath), 1);
    });

    test('新版库（v9）打不开：文案说明请用新版打开或备份恢复，原库不动', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      final raw = sqlite3.sqlite3.open(dbPath);
      try {
        raw.execute('PRAGMA user_version = 9');
      } finally {
        raw.close();
      }

      Object? caught;
      try {
        await AppDatabase.openAt(dbPath);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<DatabaseOpenException>());
      final err = caught as DatabaseOpenException;
      expect(err.detectedVersion, 9);
      expect(err.message, contains('新版格式（v9）'));
      expect(err.message, contains('旧版应用也打不开'));
      expect(err.message, contains('请用备份恢复'));
      expect(File(dbPath).existsSync(), isTrue);
      expect(_questionCount(dbPath), 1);
    });

    test('fromCause 文案：版本读不到时不写错版本，仍有备份恢复指引', () {
      final err = DatabaseOpenException.fromCause(
        dbPath: p.join('不存在的目录', 'quiz-master2.db'),
        cause: StateError('boom'),
      );
      expect(err.detectedVersion, isNull);
      expect(err.message, contains('无法确认数据库版本'));
      expect(err.message, contains('请用备份恢复'));
      expect(err.message, contains('不要删除数据库文件'));
    });
  });

  group('P1-C2 逃生口：在打不开的库上用备份恢复', () {
    test('zip 备份恢复：原库改名隔离不删除，新库里题还在', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      // 先从健康库导出备份，再打坏库。
      final db = await AppDatabase.openAt(dbPath);
      final zipBytes = await AppDatabase.exportBackupZipFrom(
        db,
        dataDir: tmp.path,
      );
      await db.close();
      _breakFsrsTable(dbPath);
      await expectLater(
        AppDatabase.openAt(dbPath),
        throwsA(isA<DatabaseOpenException>()),
      );

      final result = await AppDatabase.restoreBackupOverUnopenableDatabase(
        dbPath: dbPath,
        zipBytes: zipBytes,
      );
      // 隔离文件存在（改名，不是删除）。
      expect(result.quarantinedPath, isNotNull);
      expect(File(result.quarantinedPath!).existsSync(), isTrue);
      expect(result.quarantinedPath, contains('.unopenable-'));
      // 隔离文件里题还在。
      expect(_questionCount(result.quarantinedPath!), 1);
      // 恢复后的库里题回来了（单例已接管，不用重启）。
      final restored = await AppDatabase.allQuestionsFrom(result.db);
      expect(restored.map((q) => q.id), contains('q1'));
      // 关掉接管的库再重开一次：恢复是持久的。
      await AppDatabase.resetForTest();
      final reopened = await AppDatabase.openAt(dbPath);
      addTearDown(() async {
        try {
          await reopened.close();
        } catch (_) {}
      });
      final again = await AppDatabase.allQuestionsFrom(reopened);
      expect(again.map((q) => q.id), contains('q1'));
      await reopened.close();
    });

    test('JSON 备份恢复：同样隔离原库、题回来', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      final db = await AppDatabase.openAt(dbPath);
      final jsonText = await AppDatabase.exportBackupJsonFrom(db);
      await db.close();
      _breakFsrsTable(dbPath);

      final result = await AppDatabase.restoreBackupOverUnopenableDatabase(
        dbPath: dbPath,
        jsonData: jsonDecode(jsonText) as Map<String, dynamic>,
      );
      expect(result.quarantinedPath, isNotNull);
      expect(File(result.quarantinedPath!).existsSync(), isTrue);
      final restored = await AppDatabase.allQuestionsFrom(result.db);
      expect(restored.map((q) => q.id), contains('q1'));
    });

    test('备份不对：原库原地不动，不产生隔离文件', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      _breakFsrsTable(dbPath);

      // [0,1,2,3] 不是 zip 也不是 JSON：读 zip 即拒，原库不动。
      await expectLater(
        AppDatabase.restoreBackupOverUnopenableDatabase(
          dbPath: dbPath,
          zipBytes: [0, 1, 2, 3],
        ),
        throwsA(isA<BackupRestoreException>()),
      );
      expect(File(dbPath).existsSync(), isTrue);
      expect(_questionCount(dbPath), 1);
      final leftovers = tmp
          .listSync()
          .where((e) => e.path.contains('.unopenable-'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('恢复时导入失败：新库删掉，原库放回原处', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      final db = await AppDatabase.openAt(dbPath);
      final zipBytes = await AppDatabase.exportBackupZipFrom(
        db,
        dataDir: tmp.path,
      );
      await db.close();
      _breakFsrsTable(dbPath);
      // 在合法备份里加一个不支持的文件条目：JSON 校验通过、隔离已
      // 发生，导入在文件进位前拒绝——走“放回原处”补偿分支。
      final archive = ZipDecoder().decodeBytes(zipBytes);
      archive.addFile(ArchiveFile('evil.txt', 3, [1, 2, 3]));
      final badZip = ZipEncoder().encode(archive);
      Object? caught;
      try {
        await AppDatabase.restoreBackupOverUnopenableDatabase(
          dbPath: dbPath,
          zipBytes: badZip,
        );
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<BackupRestoreException>());
      expect(
        (caught as BackupRestoreException).message,
        contains('放回原处'),
      );
      expect(File(dbPath).existsSync(), isTrue);
      expect(_questionCount(dbPath), 1);
      expect(
        tmp.listSync().where((e) => e.path.contains('.unopenable-')),
        isEmpty,
      );
    });

    test('P0-N2：数据目录残留损坏 restore-journal.json 时逃生口不死锁且可恢复', () async {
      final tmp = await _freshDir();
      final dbPath = await _healthyDbFile(tmp);
      final db = await AppDatabase.openAt(dbPath);
      final zipBytes = await AppDatabase.exportBackupZipFrom(
        db,
        dataDir: tmp.path,
      );
      await db.close();
      // 模拟崩溃后留下的损坏恢复日志（正是触发 JournalCorruptException 的场景）。
      final journalFile = File(p.join(tmp.path, 'restore-journal.json'));
      await journalFile.writeAsString('{broken-json');

      final res = await AppDatabase.restoreBackupOverUnopenableDatabase(
        dbPath: dbPath,
        zipBytes: zipBytes,
      );
      expect(res.quarantinedPath, isNotNull);
      expect(journalFile.existsSync(), isFalse);
      final count = (await res.db.customSelect('SELECT * FROM questions').get()).length;
      expect(count, 1);
    });
  });

  group('P1-C2 恢复屏可达', () {
    testWidgets('文案、重试、选备份恢复都在屏上；恢复成功后可进入应用', (
      tester,
    ) async {
      // 准备工作全是真实 IO（建临时目录/开库/导备份/写备份文件），
      // testWidgets 体在 fake async 区，直接 await 会永远卡死——
      // 全部包进 runAsync（仓内 b11_8 / sim-a 同款惯用法）。
      late Directory tmp;
      late String dbPath;
      late File backupFile;
      late QuizDatabase adopted;
      await tester.runAsync(() async {
        tmp = await _freshDir();
        dbPath = await _healthyDbFile(tmp);
        final db = await AppDatabase.openAt(dbPath);
        final zipBytes = await AppDatabase.exportBackupZipFrom(
          db,
          dataDir: tmp.path,
        );
        await db.close();
        backupFile = File(p.join(tmp.path, 'backup.qm2backup'));
        await backupFile.writeAsBytes(zipBytes);
        adopted = await AppDatabase.openForTest();
      });
      addTearDown(() async {
        try {
          await adopted.close();
        } catch (_) {}
      });
      final error = DatabaseOpenException(
        dbPath: dbPath,
        cause: StateError('fsrs_cards 表不存在'),
        detectedVersion: 8,
      );
      var retried = false;
      var entered = false;
      var restoreCalled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: DatabaseUnopenableScreen(
            error: error,
            onRetry: () => retried = true,
            onRestored: () => entered = true,
            onExit: () {},
            pickBackupPath: () async => backupFile.path,
            performRestore: ({zipBytes, jsonData}) async {
              restoreCalled = true;
              return (
                db: adopted,
                quarantinedPath: '$dbPath.unopenable-20261201-100000',
                warnings: const <String>[],
              );
            },
          ),
        ),
      );
      await tester.pump();

      // 文案齐全：标题 + 备份恢复指引 + 不要删库 + v8 说明 + 库路径。
      expect(find.text('数据库打不开'), findsOneWidget);
      expect(find.textContaining('请用备份恢复'), findsOneWidget);
      expect(find.textContaining('不要删除数据库文件'), findsOneWidget);
      expect(find.textContaining('v8'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && (w.data ?? '').contains(dbPath),
        ),
        findsOneWidget,
      );
      expect(find.text('选择备份文件并恢复'), findsOneWidget);
      expect(find.text('重试打开数据库'), findsOneWidget);
      expect(find.text('知道了，退出'), findsOneWidget);

      // 重试可点。
      await tester.tap(find.text('重试打开数据库'));
      await tester.pump();
      expect(retried, isTrue);

      // 选备份恢复可点：选文件 → 确认 → 恢复成功 → 进入应用。
      // 读备份文件是真实 IO，须切回真实异步等它完成（fake async
      // 区里直接 pump 会挂住，见 integration_test 注释）。
      await tester.tap(find.text('选择备份文件并恢复'));
      await _pumpUntil(
        tester,
        () => find.text('用这个备份恢复吗？').evaluate().isNotEmpty,
        reason: '确认恢复框没出来',
      );
      expect(find.textContaining('1 道题'), findsOneWidget);
      await tester.tap(find.text('确认恢复'));
      await _pumpUntil(
        tester,
        () =>
            restoreCalled &&
            find.text('进入应用').evaluate().isNotEmpty,
        reason: '恢复成功没出来',
      );
      expect(find.textContaining('恢复成功'), findsOneWidget);
      expect(find.text('进入应用'), findsOneWidget);
      await tester.tap(find.text('进入应用'));
      await tester.pump();
      expect(entered, isTrue);
    });

    test('P1-B1：恢复含 reviewJoined=true 但缺 fsrs_cards 的备份时，立即可得 FSRS 卡片与 optionContents', () async {
      final dir = await _freshDir();
      final dbPath = await _healthyDbFile(dir);
      AppDatabase.testDataDirectory = dir.path;
      AppDatabase.testMarkerDirectory = dir.path;
      final appDb = AppDatabase.instance;
      final d0 = await appDb.db;
      await AppDatabase.upsertQuestionInto(
        d0,
        Question(
          id: 'q-old',
          title: '旧题',
          subjectId: 'math',
          ocrRaw: jsonEncode({
            'md_results': '下列正确的是\nA. \$1\$\nB. \$2\$',
            'layout_details': <Object?>[],
          }),
          ocrStem: '下列正确的是',
          isOrganized: true,
          reviewJoined: true,
          questionType: 'choice_single',
          createdAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        ),
      );
      final rawJson = jsonDecode(await appDb.exportBackupJson())
          as Map<String, dynamic>;
      // 模拟老版本/v7 备份：没有 fsrs_cards / fsrs_migration_log，且 questions 行未预填 option_contents。
      rawJson['fsrs_cards'] = <Map<String, dynamic>>[];
      rawJson['fsrs_migration_log'] = <Map<String, dynamic>>[];
      for (final row in (rawJson['questions'] as List)) {
        final m = row as Map<String, dynamic>;
        m['option_contents'] = null;
      }
      await appDb.importBackupJson(rawJson);
      final d = await appDb.db;
      final cardRows = await d
          .customSelect("SELECT question_id FROM fsrs_cards WHERE question_id = 'q-old'")
          .get();
      expect(cardRows, hasLength(1));
      final qRow = await d
          .customSelect("SELECT option_contents FROM questions WHERE id = 'q-old'")
          .getSingle();
      expect((qRow.data['option_contents'] as String?) ?? '', isNotEmpty);
      expect(File(dbPath).existsSync(), isTrue);
    });
  });
}

/// 有界手动 pump（b11_8_export_image_test / sim-a 同款惯用法）：
/// 每轮先 pump 一帧看条件，再切回真实异步等一轮、再 pump 渲染，
/// 直到条件成立或超限失败。读备份文件是两次真实 IO（length +
/// readAsBytes），每轮只能推进一次，单轮 helper 到不了确认框。
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  int maxRounds = 60,
}) async {
  for (var i = 0; i < maxRounds; i++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    if (condition()) return;
  }
  fail('界面未稳定：$reason');
}
