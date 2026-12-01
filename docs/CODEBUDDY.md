# CodeBuddy 交接说明（quiz-master2）

> 给接手这个项目的 AI 编程助手（CodeBuddy）看的。先读完下面列出的文档再动手。
> 负责人是 Meng，他本人也在用 CodeBuddy 维护这个项目；推代码前必须经他确认。

## 项目是什么

- **quiz-master2**：Windows 个人智能错题本，只给单个大学生自己用。
- 技术栈：**Flutter 3.47.9 / Dart 3.13.7 + SQLite**，Windows 个人版已闭环；
  Android 上线在即（门槛见独立评审 `docs/独立评审-20261201.md` §5 Top 5）。
- 核心流程：收集 → 整理 → 复习 → 掌握。错题管理是主线，复习是 FSRS-6
  三步（看题 → 作答 → 核对），软件不判定掌握，只排间隔、记对错、展示薄弱点。
- 仓库：`MengYC1116/quiz-master2-F`，当前工作分支 **`copy-review`**
  （本地 head `46ccac7`，远端 head `db2a0949`）。

## 先读这三份文档（按顺序）

1. **`docs/代码地图.md`**——代码地图：目录、数据流、九页地图、Dart 速成、常见任务手册。看不懂代码时先翻它。
2. **`docs/decision-log.md`**——决策记录 D-00～D-266：所有已定事项（技术选型、数据库位置、演示数据等）。有疑问先查这里，不要凭感觉改。
3. **`docs/ui-replication/R11-REPORT.md`**——R11 最终验收报告（有条件通过）：九页完成情况、视觉对照结果、未解决问题清单（§8）、Win11 待验证事项（§9）。

## 硬边界（绝不能碰，除非 Meng 明确说可以）

1. 不改 SQLite Schema，除非按代码地图 §6 的迁移流程走：改 `createTablesImpl`
   + 在 `onUpgrade` 里加一步链式迁移（保留数据）+ 改 `schemaVersion` +
   加迁移测试。直接删库重建、只改建表语句不写迁移，都是禁止的（只有 v1
   老库仍走删掉重建，见代码地图 §3）。
2. 不改业务规则、数据口径、状态机（FSRS 调度口径、每日新增上限、分页默认值等）。
3. 不增删产品功能，不改已定的产品决策。
4. 不升级依赖，不改 `pubspec.lock`，不换技术栈。
5. 不动本项目范围外的目录，不删旧备份和原始材料。
6. **不擅自 commit、push**。改完先在本地验证，报给 Meng，他确认后才推。
7. HTML 交互原型（`docs/` 外的 `quiz-master2-jiao-hu-yuan-xing.html`，SHA256 `18c8c434…35e1`）是唯一视觉目标；原型里的死代码（旧翻卡模型、静态演示数字、学科管理死按钮）不实现。

## 改完必须验证（缺一不可）

```powershell
flutter analyze        # 必须 0 问题
flutter test           # 必须全过
flutter build windows --release   # Win11 上必须构建成功
```

界面改动还要在真机窗口里跑一遍、截图，和 HTML 原型对照；Linux 构建成功不替代 Win11 真机验收（字体、DPI、尺寸要在 Win11 上复核）。

## 当前状态（2026-12-01）

- R0–R11 UI 重构、§8 与 P0–P3 实施已完成并推送；分支 **`copy-review`**，
  本地 head 为 `46ccac7`（以 `git log` 为准），远端 head 为 `db2a0949`
  （快照推送不写本地历史）。
- 其后已做 FSRS 迁移（schema v8）、PDF/Word 导出、批量操作栏、复习三步
  简化等功能批；全量测试已跑到第 13 轮 **+3383 全绿**（2026-11-30）。
  独立评审已做完（见 `docs/独立评审-20261201.md`）：Windows 个人版已真实
  闭环、可交付；必须修批是文档批（本文件、README、代码地图、四方分工）
  与 Android 上线门槛 Top 5。
- 在 Meng 明确批准之前，**不要 push**。也不要 commit、reset、checkout——
  只改文件，不动 git 历史。
- **Batch 4 God 类拆分已完成，已随 Batch 5 一并推送**（Meng 2026-11-14
  批准“马上拆就行”，后追加 `wrongbook_page.dart`；纯重构，不改行为、
  不修 bug、不加功能；细节见 `docs/ui-replication/B4-SUMMARY.md`）：
  - `lib/data/database.dart` 3191 行 → 541 行入口 + **15 个** `db_*.dart`
    part 文件（`db_paths` / `db_schema` / `db_storage` / `db_codec` /
    `db_questions` / `db_option_contents` / `db_catalog` / `db_collect` /
    `db_orphans` / `db_settings` / `db_recently_viewed` / `db_ocr_jobs` /
    `db_saved_searches` / `db_backup` / `db_fsrs`；同一库 `part` / `part of`，
    对外接口零调整，找实现先看入口文件的 `part` 声明与转发行）；
  - `lib/modules/collect/collect_page.dart` 3349 行 → 1316 行入口 +
    `box_editor.dart`（修框编辑器）+ `collect_widgets.dart`；
  - `lib/modules/wrongbook/wrongbook_page.dart` 3718 行 → 1141 行入口 +
    5 个 `wrongbook_*.dart` part 文件（`wrongbook_shelf` /
    `wrongbook_directory` / `wrongbook_list` / `wrongbook_cover` /
    `wrongbook_widgets`）。
  - 拆分后协调员最终统一验证：`flutter analyze` 0 问题、全量测试
    **628/628 通过**（以上行数与测试数均为 Batch 4 结束时，2026-11-14）。
- YOLO 第 1 层已接真模型（`lib/services/yolo_onnx_service.dart`，
  加载 `assets/models/question/yolo11s-question-v1.onnx`，
  `hasRealModel` 为真当且仅当模型成功加载；依赖 `onnxruntime ^1.4.1`，
  D-23 已 pin）。模型文件约 38MB，由 Meng 自己放进工作树，
  **不进仓库**（`git ls-files assets/models/` 里只有 README）。
  第 2 层暂缓：`intraEnabled = false`，再接入点见该文件注释
  （模型放回 `assets/models/intra/`、开关改 true、实现 `_detectIntra`）。
- Schema 是 **v8**：`AppDatabase.schemaVersion = 8`，`createTables` 建
  **20 张表**（17 张 + FSRS 3 张：`fsrs_cards` / `fsrs_events` /
  `fsrs_migration_log`），链式迁移 2→8（`lib/data/drift/quiz_database.dart:86`
  起的 `onUpgrade`；D-257 v6→v7、P5 v7→v8，两次迁移都保留数据）。
  只有 v1 老库仍走删掉重建（`deleteLegacyDatabaseIfPresent` 预检）。
  备份/恢复共用 `backupTables` 清单（19 张表在里面，20 张表里除
  `saved_searches` 外全在），备份是含文件的 zip。
- 演示库是 **v2**（转换副本，9 道题，`user_version = 2`；v1 原件只留在
  `~/workspace/demo-db-backup/quiz-master2.db` 作备份，别直接放到 live
  位置——应用第一次打开 v1 库仍会删掉重建为空库）。跑测试、跑应用前先
  备份演示库，完事恢复原状并核对无变化。测试本身已隔离，不碰真实库：
  `AppDatabase.openForTest()` 开测试库（只建表不播种）、
  `resetForTest()` 复位单例与测试目录重定向、
  `testDataDirectory` 重定向数据目录与导入复制目标；
  新测试按这个模式写（临时目录 + 测后 `resetForTest()`）。
- 第三批后的关键行为（2026-11-14，细节见 `docs/代码地图.md` 第 3–4 节
  与 `docs/ui-replication/B3-*.md`）：路径删除安全（`resolveDataPath`
  默认拒绝对路径）、删除确认全项目统一模态 `AlertDialog`、
  P1-2 多页 PDF 未框页保留在任务里（确认前弹框提示页数）。
  二层模型已随第八批第 2 项移除（B8-2，2026-11-15，见
  `docs/ui-replication/B8-2-LAYER2-REMOVAL.md`）：内框模式、题干/选项/
  配图类型选择、二层切片与叠加层全部删除，只留 `intraEnabled` 开关 +
  `_detectIntra` 占位与 `question_boxes` 表两处重接入点。

## 工作方式

- 一次只做一件事，做完一项汇报一次：改了什么、怎么验证的、截图、还有什么没解决。
- 遇到要 Meng 裁决的点（两个页面对同一功能说法不一致、原型在 Flutter 里实现不了），停下来记进 `docs/decision-log.md`，按自己的判断先写、继续往下做，等他事后定——不要中途反复问。
- 回复用简体中文，简短，先说结论。
