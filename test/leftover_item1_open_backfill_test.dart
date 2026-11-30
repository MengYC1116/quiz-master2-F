// 遗留① 回归测试：生产开库路径必须自动触发缺卡补建。
//
// 场景复刻演示库现状：文件库由不带 onBeforeOpen 的旧打开方式建成
// （openForTest，只建表——等价于补建代码落地 8dd0bc5 之前建的库），
// 库里已有 7 道 reviewJoined=1 无卡题 + 1 道已有卡的题 +
// 1 道未加入题；随后用生产开库路径 AppDatabase.openAt 打开，
// onBeforeOpen 必须补建 7 张卡、已有卡一根指头都不碰、未加入题不补、
// 再打开幂等。
// 此前补建测试只直接调 backfillMissingFsrsCardsIntoImpl，不覆盖开库
// 接线——接线一旦在重构中丢掉，全部旧测试仍绿，本测试是唯一防线。
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:quiz_master2/data/database.dart';
import 'package:quiz_master2/data/drift/quiz_database.dart';
import 'package:quiz_master2/data/review_scheduler.dart';
import 'package:quiz_master2/models/models.dart';

/// 演示库先验案例的 7 道缺卡题（reviewJoined=1、无卡）。
const _demoMissingIds = [
  'q-eng-1',
  'q-eng-2',
  'q-math-1',
  'q-math-2',
  'q-math-3',
  'q-pol-1',
  'q-pol-3',
];

Question _q(String id, {bool reviewJoined = true}) => Question(
  id: id,
  title: '题 $id',
  subjectId: 'math',
  errorTypes: const ['概念不清'],
  createdAt: DateTime(2026, 11, 8),
  isOrganized: true,
  reviewJoined: reviewJoined,
  sliceKind: 'material',
  sliceText: '题：$id',
  contentVersion: 1,
);

Future<Map<String, dynamic>?> _cardRow(
  QuizDatabase db,
  String questionId,
) async {
  final row = await db
      .customSelect(
        'SELECT * FROM fsrs_cards WHERE question_id = ?',
        variables: [Variable.withString(questionId)],
      )
      .getSingleOrNull();
  return row?.data;
}

Future<int> _cardCount(QuizDatabase db) async => (await db
        .customSelect('SELECT COUNT(*) AS n FROM fsrs_cards')
        .getSingle())
    .data['n'] as int;

Future<int> _backfillLogRows(QuizDatabase db) async => (await db
        .customSelect(
          "SELECT COUNT(*) AS n FROM fsrs_migration_log WHERE source = ? AND status = 'completed'",
          variables: [Variable.withString(backfillMissingCardsSource)],
        )
        .getSingle())
    .data['n'] as int;

void main() {
  group('生产开库自动补建缺卡（遗留①）', () {
    late String dbPath;
    late Map<String, Object?> hasCardBefore;

    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('qm2-leftover1-');
      dbPath = '${dir.path}/demo-legacy.db';
      // 旧方式建库：只建表，不跑 onBeforeOpen（= 补建代码落地前的库）。
      final legacy = await AppDatabase.openForTest(path: dbPath);
      for (final id in _demoMissingIds) {
        await AppDatabase.upsertQuestionInto(legacy, _q(id));
      }
      // 已有卡的题：先建卡再正式答对一次（Good），卡片进入已开始状态。
      await AppDatabase.upsertQuestionInto(legacy, _q('q-has-card'));
      final scheduler = FsrsReviewScheduler(
        config: const SchedulerConfig(enableFuzzing: false),
        store: SqliteCardStore.forDatabase(legacy),
      );
      await scheduler.recordAnswer(
        'q-has-card',
        ReviewResult.good,
        DateTime.utc(2026, 11, 26, 10),
        'test-legacy-has-card-1',
      );
      hasCardBefore = (await _cardRow(legacy, 'q-has-card'))!;
      // 未加入复习的题：无卡，补建不应碰它。
      await AppDatabase.upsertQuestionInto(
        legacy,
        _q('q-not-joined', reviewJoined: false),
      );
      // 建库时补建未跑：log 里没有 backfill 行。
      expect(await _backfillLogRows(legacy), 0);
      await legacy.close();
    });

    tearDown(() async {
      await AppDatabase.resetForTest();
    });

    test('openAt 打开即补建 7 张卡，已有卡不动，未加入题不补', () async {
      final db = await AppDatabase.openAt(dbPath);
      try {
        expect(await _cardCount(db), 8);
        for (final id in _demoMissingIds) {
          final row = await _cardRow(db, id);
          expect(row, isNotNull, reason: '$id 应补出一张卡');
          // 未开始新卡：firstReviewedAt 为空。
          expect(row!['first_reviewed_at'], isNull);
        }
        // 已有卡的题状态不动。
        final after = (await _cardRow(db, 'q-has-card'))!;
        expect(after['card_state_json'], hasCardBefore['card_state_json']);
        expect(after['next_due_at'], hasCardBefore['next_due_at']);
        expect(
          after['first_reviewed_at'],
          hasCardBefore['first_reviewed_at'],
        );
        expect(after['card_id'], hasCardBefore['card_id']);
        // 未加入的题不补建。
        expect(await _cardRow(db, 'q-not-joined'), isNull);
        // 日志只一行 completed，audit 对得上。
        expect(await _backfillLogRows(db), 1);
        final auditRow = (await db
                .customSelect(
                  'SELECT audit_json FROM fsrs_migration_log WHERE source = ?',
                  variables: [
                    Variable.withString(backfillMissingCardsSource),
                  ],
                )
                .getSingle())
            .data;
        final audit =
            jsonDecode(auditRow['audit_json'] as String)
                as Map<String, dynamic>;
        expect(
          (audit['backfilledQuestionIds'] as List).toSet(),
          _demoMissingIds.toSet(),
        );
        expect(audit['backfilledCount'], 7);
        expect(audit['skippedWithCardCount'], 1);
      } finally {
        await db.close();
      }
    });

    test('再次打开幂等：卡数与日志行数不变', () async {
      final db1 = await AppDatabase.openAt(dbPath);
      await db1.close();
      final db2 = await AppDatabase.openAt(dbPath);
      try {
        expect(await _cardCount(db2), 8);
        expect(await _backfillLogRows(db2), 1);
      } finally {
        await db2.close();
      }
    });
  });
}
