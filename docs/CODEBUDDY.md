# CodeBuddy 交接说明（quiz-master2）

> 给接手这个项目的 AI 编程助手（CodeBuddy）看的。先读完下面列出的文档再动手。
> 负责人是 Meng，他本人也在用 CodeBuddy 维护这个项目；推代码前必须经他确认。

## 项目是什么

- **quiz-master2**：Windows 个人智能错题本，只给单个大学生自己用。
- 技术栈：**Flutter 3.47.9 / Dart 3.13.7 + SQLite**，Windows 个人版已闭环完成
  **D-268 Windows 封版总批次**（3 P0 + 33 P1，详见 `docs/独立评审-antigravity-20261204.md`）；
  Android 端按 **D-267** 暂缓（仅补齐 `android:allowBackup="false"` 安全基线）。
- 核心流程：收集 → 整理 → 复习（FSRS-6 三步：看题 → 作答 → 核对）。软件不判定掌握，
  只排间隔、记对错、展示薄弱点。
- 当前工作分支：**`ui-replication`**（基线 `060cb7a0` + D-268 本批未提交修改）。

## 先读这三份文档（按顺序）

1. **`docs/代码地图.md`**——代码地图：目录、数据流、九页地图、Dart 速成、常见任务手册。看不懂代码时先翻它。
2. **`docs/decision-log.md`**——决策记录 D-00～D-268：所有已定事项（技术选型、数据库位置、FSRS 与封版口径等）。有疑问先查这里，不要凭感觉改。
3. **`docs/独立评审-antigravity-20261204.md`**——最新深度独立审核报告（P0/P1/P2/Android 全维度现状与边界清单）。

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

## 当前状态（2026-12-04）

- 当前分支：**`ui-replication`**（已合入必须修批 3/3，并完成 **D-268 Windows 封版总批次**）；
  `flutter analyze` 0 问题、全量测试 **`+3405 ~29 -0`**、`flutter build windows --release` 通过。
  Android 端按 **D-267** 继续推迟（不计入 Windows 封版门槛）。
- 在 Meng 明确批准之前，**不要 push**。也不要 commit、reset、checkout——
  只改文件，不动 git 历史。
- YOLO 第 1 层已接真模型（`lib/services/yolo_onnx_service.dart`，
  加载 `assets/models/question/yolo11s-question-v1.onnx`，
  `hasRealModel` 为真当且仅当模型成功加载；依赖 `onnxruntime ^1.4.1`，
  D-23 已 pin）。模型文件约 38MB（38,432,570 字节），由 Meng 自己放进工作树，
  **不进仓库**（`assets/models/question/` 下已有受跟踪的 `README.md` 占位）。
  第 2 层已按 B8-2 移除，仅留 `intraEnabled = false` 与 `_detectIntra` 占位重接入点。
- Schema 是 **v8**：`AppDatabase.schemaVersion = 8`，`createTables` 建
  **20 张表**（17 张 + FSRS 3 张：`fsrs_cards` / `fsrs_events` /
  `fsrs_migration_log`；D-268 幂等补建 `idx_questions_subject_org_arch_created` 索引），
  链式迁移 2→8（`lib/data/drift/quiz_database.dart:86`
  起的 `onUpgrade`；D-257 v6→v7、P5 v7→v8，两次迁移都保留数据）。
  只有 v1 老库仍走删掉重建（`deleteLegacyDatabaseIfPresent` 预检）。
  备份/恢复共用 `backupTables` 清单（19 张表在里面，20 张表里除
  `saved_searches` 外全在），备份是含文件的 zip。
- 本机 `%LOCALAPPDATA%\quiz-master2\quiz-master2.db` 实为 **v8 真实库**（40 道题，
  备份在 `scratch/demo-db-backup/quiz-master2.db`，MD5 `049EEEBC05BBBD683E244002A60F3DA6`）。
  跑测试本身已隔离（`test/flutter_test_config.dart` + `AppDatabase.openForTest()` +
  `resetForTest()` + `testDataDirectory`）；`lib/data/` 已保持纯 Dart 边界（通过
  `file_lifecycle_guard.dart` 静态回调钩子与 Flutter 解耦）。

## 工作方式

- 一次只做一件事，做完一项汇报一次：改了什么、怎么验证的、截图、还有什么没解决。
- 遇到要 Meng 裁决的点（两个页面对同一功能说法不一致、原型在 Flutter 里实现不了），停下来记进 `docs/decision-log.md`，按自己的判断先写、继续往下做，等他事后定——不要中途反复问。
- 回复用简体中文，简短，先说结论。
