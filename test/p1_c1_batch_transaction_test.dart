// P1-C1 批量移入/移出/加标签/收藏/归档：整批一个事务（数据层真库测试）。
// 与批量删除 FR-37 同口径：中途失败整批回滚；新标签与逐题保存同一事务。
// 内存库，不碰真实演示库。失败注入复用 FR-37 的触发器造法
//（见 fix_batch4_test.dart）：触发器让 q2 的 UPDATE 炸，事务内先改的
// q1 必须回滚。
import 'package:flutter_test/flutter_test.dart';
import 'package:quiz_master2/data/database.dart';
import 'package:quiz_master2/data/drift/quiz_database.dart';
import 'package:quiz_master2/models/models.dart';

Question _q(
  String id, {
  List<String> folderIds = const ['f1'],
  List<String> tags = const [],
  bool isFavorite = false,
  bool isArchived = false,
}) => Question(
  id: id,
  title: '题 $id',
  subjectId: 'math',
  folderIds: folderIds,
  tags: tags,
  errorTypes: const ['计算错误'],
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
  isFavorite: isFavorite,
  isArchived: isArchived,
);

Future<List<String>> _folderIdsOf(QuizDatabase db, String id) async {
  final row = await (db.select(
    db.questions,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  return row?.folderIds ?? const [];
}

Future<Question?> _questionOf(QuizDatabase db, String id) async {
  final row = await (db.select(
    db.questions,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  if (row == null) return null;
  return _q(
    id,
    folderIds: row.folderIds,
    tags: row.tags,
    isFavorite: row.isFavorite == 1,
    isArchived: row.isArchived == 1,
  );
}

void main() {
  group('P1-C1 批量改题整批事务（内存库）', () {
    test('成功：三道题一次改文件夹，三道全进目标文件夹', () async {
      final db = await AppDatabase.openForTest();
      addTearDown(db.close);
      for (final id in ['q1', 'q2', 'q3']) {
        await AppDatabase.upsertQuestionInto(db, _q(id));
      }
      await AppDatabase.updateQuestionsBatchFrom(db, [
        _q('q1', folderIds: ['f2']),
        _q('q2', folderIds: ['f2']),
        _q('q3', folderIds: ['f2']),
      ]);
      for (final id in ['q1', 'q2', 'q3']) {
        expect(await _folderIdsOf(db, id), ['f2'], reason: id);
      }
    });

    test('中途失败整批回滚：触发器让 q2 的 UPDATE 炸，三道全留在原文件夹', () async {
      final db = await AppDatabase.openForTest();
      addTearDown(db.close);
      for (final id in ['q1', 'q2', 'q3']) {
        await AppDatabase.upsertQuestionInto(db, _q(id));
      }
      await db.customStatement(
        "CREATE TRIGGER p1c1_fail BEFORE UPDATE ON questions "
        "WHEN OLD.id = 'q2' "
        "BEGIN SELECT RAISE(ABORT, 'p1c1-injected-failure'); END;",
      );
      await expectLater(
        AppDatabase.updateQuestionsBatchFrom(db, [
          _q('q1', folderIds: ['f2']),
          _q('q2', folderIds: ['f2']),
          _q('q3', folderIds: ['f2']),
        ]),
        throwsA(isA<Exception>()),
      );
      for (final id in ['q1', 'q2', 'q3']) {
        expect(await _folderIdsOf(db, id), ['f1'], reason: id);
      }
    });

    test('新标签同事务：成功时标签入库；失败时标签也不入库', () async {
      final okDb = await AppDatabase.openForTest();
      addTearDown(okDb.close);
      await AppDatabase.upsertQuestionInto(okDb, _q('q1'));
      await AppDatabase.updateQuestionsBatchFrom(
        okDb,
        [_q('q1', tags: ['常考'])],
        newTagName: '常考',
      );
      expect(await AppDatabase.allTagsFrom(okDb), contains('常考'));
      expect((await _questionOf(okDb, 'q1'))?.tags, ['常考']);

      final failDb = await AppDatabase.openForTest();
      addTearDown(failDb.close);
      await AppDatabase.upsertQuestionInto(failDb, _q('q1'));
      await failDb.customStatement(
        "CREATE TRIGGER p1c1_fail BEFORE UPDATE ON questions "
        "WHEN OLD.id = 'q1' "
        "BEGIN SELECT RAISE(ABORT, 'p1c1-injected-failure'); END;",
      );
      await expectLater(
        AppDatabase.updateQuestionsBatchFrom(
          failDb,
          [_q('q1', tags: ['常考'])],
          newTagName: '常考',
        ),
        throwsA(isA<Exception>()),
      );
      expect(await AppDatabase.allTagsFrom(failDb), isNot(contains('常考')));
      expect((await _questionOf(failDb, 'q1'))?.tags, isEmpty);
    });

    test('空批：直接返回，不抛错，库里题不动', () async {
      final db = await AppDatabase.openForTest();
      addTearDown(db.close);
      await AppDatabase.upsertQuestionInto(db, _q('q1'));
      await AppDatabase.updateQuestionsBatchFrom(db, []);
      expect(await _folderIdsOf(db, 'q1'), ['f1']);
    });
  });
}
