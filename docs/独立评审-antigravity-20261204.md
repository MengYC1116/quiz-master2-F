# quiz-master2 独立深度审核报告（Google Antigravity）

- **审核日期**：2026-12-04
- **审核方式**：只读审核，未修改任何代码、未提交、未推送、未删文件（仅新增本报告）。采用三路并行源码审计（① 数据/FSRS/OCR/YOLO/导入导出，② 界面/文案/测试，③ 架构/安全/性能/构建/文档/Android）+ 协调员逐条源码交叉核验 + Win11 本机实跑验证。
- **审核对象**：`D:\quiz-master2-F`，分支 `ui-replication`，HEAD `060cb7a042f5d99febd78e78a0d024ac21ab4a70`（已合入 `copy-review` 必须修批 3/3）。
- **本机环境**：Windows 11，Flutter `3.47.9` / Dart `3.13.7`（未升级）；本机磁盘 `assets/models/question/yolo11s-question-v1.onnx` 存在（38,432,570 字节，未入 git）；测试前已备份 `%LOCALAPPDATA%\quiz-master2\quiz-master2.db`（实为 `user_version = 8`、40 道题的本机真实库，非 9 题演示库），审核全程前后核对 MD5 一致（`049EEEBC05BBBD683E244002A60F3DA6`）。
- **参考基线**：`docs/decision-log.md`（D-00～D-267）、`docs/代码地图.md`、`README.md`、`docs/CODEBUDDY.md`、`docs/四方分工.md`、`docs/quiz-master2-mo-kuai-bian-jie-hua-fen.md`、`独立评审-20261201.md`、`must-fix-final-report.md`。

---

## 一、总 Verdict（一页纸摘要）

### 交付结论

**Windows 个人版可作为个人日常自用版本继续使用（核心收集/整理/复习/导出闭环真实可用，`flutter analyze` 零问题，`flutter build windows --release` 干净通过），但不建议直接对外/面向他人交付或作为稳定基线封板；需先修复本轮检出的 3 项 P0 与核心业务链路的高优 P1。** Android 端按 D-267 继续推迟，不计入本次交付门槛。

本轮独立审核的价值在于：**不仅逐项核验了 12-01 必须修批的落地质量，还在 Win11 本机实跑中翻案了两个长期悬而未决的“环境/偶发”结论**——
1. 实测证实 `b2_restore_journal` 60 秒超时**不是“环境变慢、与本批无关”**，而是本批 P1-E5 在 `file_lifecycle_guard.dart` 引入 `package:flutter/*` 破坏 `lib/data/` 纯 Dart 边界导致的 **exit 254 编译秒崩回归**；
2. 两次实测确定性复现并定位了 Win11 全量 `SR3-11` 10 分钟超时根因（`detail_page_test.dart:1950` 在 `FakeAsync` 中裸写 `Future.delayed` 触发假时钟永久死锁）。

### 最大三点风险

1. **必须修批引入的底层回归与逃生口死锁，削弱了数据恢复防线（P0-N1 / P0-N2 / P1-B1 / P1-B2）**
   - `file_lifecycle_guard.dart:61-62` 引入 `dart:ui` 传染给 `restore_journal.dart`，导致 Linux 与 Win11 双平台的崩溃恢复独立 worker 全部无法编译运行；
   - P1-C2 恢复屏在面对 `JournalCorruptException` 或残留 `restore-journal.json`（恰恰是 `app.dart:343` 专门路由进恢复屏的场景）时，因未一并隔离旧日志文件导致 `importBackupZipIntoImpl` 拒收，形成“恢复要求重启 → 重启又进恢复屏”的永久死锁；
   - 在线恢复 v2–v7 旧备份后未重跑 FSRS 迁移与选项回填，恢复完本次会话复习池为空直至重启；逃生口 Step-3a 失败回滚未先删半成品库即 rename，Windows 上静默失败却谎报“原库已放回”。
2. **大学错题本核心高频业务链路（FSRS / OCR / Word 导出）存在真实功能断裂（P1-C1 / P1-C2 / P1-D1 / P1-D2 / P1-D4 / P1-A1 / P1-F1）**
   - **FSRS**：取消加入复习后，首页/角标/复习页仍计入幽灵到期数且批量入口再也无法把该题重新加入复习；精确毫秒到期判定与本地日历日「今日到期」分组口径分裂，晚间复习的题次日白天挂在「今日到期」却显示“到期 0 道”且禁点开练；
   - **OCR**：`hasBalancedLatex` 要求 `()`/`[]` 严格同类配对，误杀全部数学半开区间（如 `$[0, 1)$`、`$(-\infty, 2]$`），直接丢弃整题 `ocr_stem`/`option_contents`/分类；`_flattenForScan` 在公式保护前盲跑 `<[^>]*>` 吞掉不等号选项（`A. $x < 1$ B. $x > 2$`）；选项编辑器与表格草稿直接向用户外露 `$...$` LaTeX 源码；`stem_correction.dart` 绕过 Repository 写 Drift，漏调 FSRS 重置钩子且丢 `optionContents`；
   - **导出**：Word C 路线遇竖长配图先缩高再查 DPI 必抛 `StateError` 整单崩溃；取消确认步泄漏监听器导致下次后台导出叠弹多个完成框且切换页面后触发 deactivated context 崩溃。
3. **仓库干净检出硬断链、入口文档大面积自相矛盾与千题规模性能隐患（P0-N3 / P1-L1 / P1-L2 / P1-J1～J5）**
   - `pubspec.yaml:95` 声明的 `- assets/models/question/` 目录在 git 中无任何跟踪文件，任何 fresh clone 均无法直接完成 `flutter build`；
   - 12-01 必须修批（A 包）虽修了最致命的 schema v2 / 错因状态机主段落，但 `docs/代码地图.md` 仍有 15+ 处错漏与文内自相矛盾，`CODEBUDDY.md`/`四方分工.md` 仍写“Android 上线在即”与 D-267 正面冲突；
   - 上千题后存在首页+角标 8 次全表扫描与 `repository.dart:326` 的 $O(N^2 \log N)$ 排序、报告页单帧重算 `6 + 学科数` 次全量统计、`Ctrl+K` 跑上百次全库 `filteredAll()` + 排序、以及冷启动对全部非选择题永久重跑 `ocr_raw` + `splitStem` 解析等显著性能瓶颈。

---

## 二、12-01 评审 8 个 P0 逐项复核结果

| 12-01 编号 | 原问题摘要 | 复核结论 | 实证证据（文件:行号 / 命令结果） |
|---|---|---|---|
| **P0-1** | YOLO 模型不在仓库，fresh clone 自动切题静默失效 | **⚠️ 部分通过（运行期提示已做，但 fresh clone 仍硬构建失败且文档自相矛盾）** | **已落实**：`lib/services/yolo_onnx_service.dart:289-310` 已改为先 `rootBundle.load` 再 `OrtEnv.instance.init()`，`consumeModelMissingHint()` 每会话一次，4 处落点（`collect_notifier.dart:1004`、`box_editor.dart:494, 556, 605`）均已接线；`yolo_onnx_service_test.dart` 与 `b25_yolo_probe_test.dart` 在本机 Win11 均通过（+50，真 ORT 1.15.1 推理跑通）。<br>**未闭环**：① `git ls-files assets/models/question/` 为空，fresh clone 缺此目录直接令 `pubspec.yaml:95` 报错编不过（见 **P0-N3**）；② `docs/代码地图.md:1236-1237` 仍保留旧占位框 `box-q1` 与紧邻 `:1238-1240` 自相矛盾（见 **P1-L1**）；③ `assets/models/README.md` 仍指引放 `best.onnx`；④ 四处 UI 消费点无 widget 测试覆盖（见 **P1-H2**）。 |
| **P0-2** | 代码地图与 CODEBUDDY 的“无迁移、旧库删掉重建”会销毁用户数据 | **⚠️ 部分通过（主段落已改，但残余冲突仍多）** | **已落实**：`docs/代码地图.md:207-230, 1128-1154`、`docs/CODEBUDDY.md:24-27, 81-87`、`README.md:59-65` 已更新为 schema v8 / 20 张表 / 链式迁移 2→8（仅 v1 删库）。<br>**未闭环**：`docs/代码地图.md:88` 仍写演示库是 v1、`:308` 写 v2（实际已是 v8）；`:109-119` 表格仍只列 10 个 part 漏 5 个；`:1148` 改表手册仍教改旧 `_toRow/_fromRow` 而非 Drift；`CODEBUDDY.md:10, 53-54` 与 `四方分工.md:61-68` 仍称“Android 上线在即/修 Android Top 5”（与 D-267 冲突）且引用仓内不存在的 `docs/独立评审-20261201.md`（详见 **P1-L1 / P1-L2**）。 |
| **P0-3** | 代码地图 §3 整节教已退役的错因状态机 | **⚠️ 部分通过（§3 正文已删改，但 §4/§5/§6/§8 多处残留）** | **已落实**：`docs/代码地图.md:431-460` 已替换为“复习模型（FSRS-6，三步）”，旧 `CauseStatus`/`cureChecks`/`recordSelfCheck` 章节已删除。<br>**未闭环**：`docs/代码地图.md:570` 仍教调已删的 `repo.syncCauseRecords()`；`:755-756, 811, 836, 1007` Dart 速成代码例仍大量引用已删的 `CauseRecord.solvedCount`/`lastCheck`/`causeRecords()`；`:1226` 仍写“错题本默认不显示已掌握的题”；`docs/quiz-master2-mo-kuai-bian-jie-hua-fen.md` 全文仍停留在旧治愈状态机时代（详见 **P1-L1 / P1-L3**）。 |
| **P0-4** | Android 发布签名缺失、debug keystore、`0.1.0+1`、默认图标 | **⏭️ 按 D-267 推迟（确认未修）** | `android/app/build.gradle.kts:36` 仍为 `signingConfig = signingConfigs.getByName("debug")`；`pubspec.yaml:5` 仍为 `0.1.0+1`；`AndroidManifest.xml:6` 仍为 `quiz_master2`；`applicationId` 含大写 `com.ZhiCuoBen.quizmaster2`；无 `.jks`/`.keystore`/AAB（记入第四节 Android 差距清单）。 |
| **P0-5** | D-253 修复后从未在小米 14 真机复验 | **⏭️ 按 D-267 推迟（确认未修）** | `docs/decision-log.md:2415-2425` 后无真机复验记录；D-253 仅由 `test/b24_android_data_dir_test.dart` 纯函数单测覆盖；仓内无新 APK 产物（记入第四节）。 |
| **P0-6** | 到期复习提醒“死开关”（设置页有开关与时间但无通知调度） | **✅ 设置页入口已下线（但需勘误事实：20:00 应用内弹窗仍存在且不可关闭）** | **已落实**：`lib/modules/settings/settings_page.dart:1050-1054` 已移除开关与提醒时间入口，`_pickNotifyTime` 已删，`settings_page_test.dart:248-257` 通过。<br>**事实勘误**：12-01 报告称 `notifyEnabled` 无消费方、`must-fix-final-report.md:184` 称 `recheck_reminder.dart` 在 `lib/` 无调用方，**均不属实**——`lib/app.dart:13, 234-295` 每次启动仍以默认 `notifyEnabled=true, notifyTime='20:00'` 调用 `shouldShowRecheckReminder`，晚 20:00 后照常弹出「该复习了」模态框且用户已无关闭入口（注：产品已定方案 B 接受现状，但该机制同步导致 `b9_3` 晚 8 点后测试必败，见 **P1-H1** 与第五节）。另在设置页新发现另一处同性质真死开关「错题本默认视图」（见 **P1-G1**）。 |
| **P0-7** | 无手机端导航与小屏适配（左导航 216px 常驻） | **⏭️ 按 D-267 推迟（确认未修）** | `lib/theme/design_tokens.dart:879-881` 仍为 `navWidth=216 / navCollapsedWidth=64`；`lib/widgets/app_shell.dart` 无窄屏/底部导航分支；全仓 0 处 `SafeArea`（记入第四节）。 |
| **P0-8** | Android 无相机拍照直拍入口 | **⏭️ 按 D-267 推迟（确认未修）** | `pubspec.yaml` 无 `image_picker`/`camera`，`AndroidManifest.xml` 无 `CAMERA`/`READ_MEDIA_IMAGES`，仅 `FilePicker` 选文件（记入第四节）。 |

> **附：12-01 必须修批其余项（P1-C1 / P1-C2 / P1-E5 / P1-F1+P2-F1~F4 / 三处一行提示）复核结论速览**
> - **P1-C1（错题本 5 批量单事务）**：✅ 错题本 5 个批量方法已正确改写为单事务整批回滚（`p1_c1_batch_transaction_test.dart` 4/4 通过）；但整理页 4 个批量操作等路径仍逐题循环（见 **P2-B2**）。
> - **P1-C2（迁移失败逃生口）**：❌ **未闭环**——`p1_c2_database_unopenable_test.dart` 8/8 通过，但新发现 3 处实质缺陷：遇 `JournalCorruptException`/pending journal 永久死锁（**P0-N2**）、恢复 v2–v7 备份后 FSRS 卡全空直至重启（**P1-B1**）、Step-3a 回滚未删半成品库且谎报已放回（**P1-B2**），外加恢复屏期间 `OcrWorker` 未暂停竞态（**P1-A3**）及整机接线零测（**P1-H2**）。
> - **P1-E5（生产删图 errno 32）**：❌ **引发 P0 回归且存在绕过点**——`p1_e5_delete_evict_retry_test.dart` 8/8 通过，但在 `file_lifecycle_guard.dart` 引入 `package:flutter/*` 击穿 `lib/data/` 纯 Dart 边界导致双平台 B2 恢复 worker 编译崩溃（**P0-N1**），且仍有 5 处关键删改名绕过守门或卸载时序不当（**P1-B3**）。
> - **P1-F1 + P2-F1～F4（灰色说明小字）**：✅ 报告列的 5+2 处已删净；另全仓补检出 7 处未列入待定清单的同类说明小字（见 **P2-G1**）。
> - **三处一行提示（P1-H2 / P1-H3 / P1-B1）**：⚠️ 均已落地；但 P1-H2 无自动化测试（**P1-H2**），P1-H3 漏告知第二云端端点“学科英文翻译”（**P1-I2**），P1-B1 存在 `clearSnackBars()` 竞态互顶、静态变量跨测污染与同句术语混用（**P2-G2**）。

---

## 三、十三维度全覆盖结论与新发现问题清单（A～M）

### 3.0 十三维度审核结论总览（A～M 全覆盖）

| 角度 | 维度名称 | 总体结论 | 主要问题编号 |
|---|---|---|---|
| **A** | 架构与分层 | 存在越层写库引发的实质数据缺陷、导航栈漏 pop、并发竞态与 11 个 >2000 行大文件；静态循环依赖为 0 | P1-A1, P1-A2, P1-A3, P1-A4, P1-A5, P2-A1 |
| **B** | 数据层（重点） | 单题写与 2→8 链式迁移整体扎实（v2→8 DDL 一致、Windows `openAtImpl` 失败确会关句柄、恢复已按每表真实主键校验）；但 P1-E5 破坏纯 Dart 边界致恢复 worker 崩，P1-C2 逃生口存死锁与回滚缺陷，在线恢复旧备份漏跑回填，恢复预检仍有缺口 | **P0-N1**, **P0-N2**, P1-B1, P1-B2, P1-B3, P2-B1, P2-B2 |
| **C** | FSRS 调度（重点） | **21 个官方 FSRS-6 权重逐值 100% 匹配**，专项练习 100% 隔离调度，`submitCheck` 单事务幂等；但存在取消复习后幽灵计数+批量重加锁死、精确毫秒 vs 本地日历日到期分裂、跳过末题原地重复 3 个真实功能 bug | P1-C1, P1-C2, P1-C3, P2-C1 |
| **D** | OCR 管线 | 队列重试/429/租约回收/超时强杀完整，破折号读成“一”可控；但 `hasBalancedLatex` 误杀全部数学半开区间、`_flattenForScan` 吞不等号选项、选项/表格编辑器违铁律外露 LaTeX 源码 | P1-D1, P1-D2, P1-D3, P1-D4, P2-D1, P2-D2 |
| **E** | YOLO 与切图 | 第 1 层推理链（本机实测 ORT 1.15.1 通过）、NMS、旋转、重叠校验扎实；但 SR3-10 自愈存陈旧快照覆盖竞态，SR3-11 首帧 `Image.file` 缺 `errorBuilder` | P1-E1, P1-E2, P2-E1, P2-E2 |
| **F** | 导入与导出 | 导入四档上限前后端一致，50 道/300 DPI/80-150 Mpx guard/`save()` await/60s watchdog/批量导出互斥全部生效；但 Word 竖长配图必崩、取消导出泄漏监听器+跨页崩溃、多页 PDF 清已整理后遗忘已拆页 | P1-F1, P1-F2, P1-F3, P2-F1 |
| **G** | 界面与体验 | 浅色蓝白统一、D-236 术语清扫基本到位、鼠标滚轮交互完整；但存在设置页死开关「默认视图」、学科封面配置失效、深色模式搜索高亮 1.07:1 不可读与命令面板硬编码纯白、6 页漏 `mounted`、`Ctrl+K` 穿透崩 | P1-G1, P1-G2, P1-G3, P1-G4, P1-G5, P1-A2, P2-G1～G7 |
| **H** | 测试质量 | 规模扎实（3,421 个 `test/` 用例调用点）；但三大已知 flake 已全部 100% 实锤定位（含 1 项 P0 生产回归），`integration_test/` 漏清 `testDataDirectory = null`，必须修批整机接线与文案存在测试缺口，测试临时目录在 Windows 创建异常 `null/` 目录 | **P0-N1**, P1-H1, P1-H2, P1-H3, P1-H4, P2-H1, P2-H2 |
| **I** | 安全与隐私 | **SQL 注入 0 风险**、API Key 安全隔离不进库/备份/日志、出站严格仅 2 个 BigModel HTTPS 端点、无误提交密钥；但迁库目标目录校验不足存误删风险、第二云端面学科翻译未告知、Android 未关 `allowBackup` | P1-I1, P1-I2, P1-I3, P2-I1 |
| **J** | 性能与规模 | 千题大库存在多个未在 12-01 暴露的新热点：首页/角标 8 次全扫 + $O(N^2 \log N)$ 排序、报告单帧重算 11 次统计、`Ctrl+K` 跑百余次全库排序、冷启动永久重解析非选择题 `ocr_raw`、UI 线程同步读 50MB PDF、导入忽视 `sourceHash` 重算全盘 SHA-256 | P1-J1, P1-J2, P1-J3, P1-J4, P1-J5, P1-J6, P1-J7 |
| **K** | 构建与发布 | 本机 `flutter build windows --release` 63.0s 干净通过，Release DLL 齐全；但 fresh clone 因空目录 `assets/models/question/` 硬构建失败，`.iss` 强制 admin + 纯英文向导，`Output/` 等未忽略，版本号 5 处分散 | **P0-N3**, P1-K1, P2-K1 |
| **L** | 文档与可维护性 | 文档体系仍无法支持新人/AI 独立接手：`代码地图.md` 仍有 15+ 处错漏自相矛盾、`README`/`CODEBUDDY`/`四方分工`/`assets/models/README`/`模块边界划分` 均严重过时或与 D-267 冲突 | P1-L1, P1-L2, P1-L3, P2-L1 |
| **M** | Android 就绪度 | 按 D-267 推迟；复核 12-01 全部缺口未动，并新发现 4 项 Android P0、3 项 P1、1 项 P2 | 详见第四节 |

---

### 3.1 P0 问题（3 项：核心链路断裂 / 恢复死锁 / 无法构建）

#### P0-N1【B 数据层 / H 测试质量】本批 P1-E5 引入 `package:flutter/*` 击穿 `lib/data/` 纯 Dart 边界，导致 Linux & Win11 崩溃恢复 worker 编译秒崩（翻案 D-267 结论）
- **文件:行号**：`lib/data/file_lifecycle_guard.dart:61-62`；`lib/data/restore_journal.dart:26, 34`；`test/b2_restore_journal_test.dart:680-682, 779, 794-812`；未追踪的 `tool/win11_b2_verify_worker.dart`
- **现象**：`lib/data/restore_journal.dart:26` 明确约束该模块为纯 Dart（不 import flutter），以便独立子进程 worker 可用纯 `dart` 运行（验证 SIGKILL / taskkill 进程强杀下的恢复日志原子性）。但本批 P1-E5（commit `060cb7a`）在 `file_lifecycle_guard.dart:61-62` 新增了 `import 'package:flutter/foundation.dart'` 与 `import 'package:flutter/painting.dart'`，而 `restore_journal.dart:34` 导入了 `file_lifecycle_guard.dart`。任何纯 `dart` 进程一旦引入 `restore_journal.dart` 均直接编译失败退出（EXIT 254）。同时 `b2_restore_journal_test.dart:779` 静默丢弃子进程 `stderr` 且 `_waitForLine`（`:794-812`）未监听 `onDone`/`exitCode`，把 0.5 秒编译崩溃伪装成 60 秒超时，导致 `must-fix-final-report.md` §8 与 D-267 误判为“环境变慢、与本批无关”。
- **证据（已在本机 Win11 实跑复现）**：
  执行 `dart run tool/win11_b2_verify_worker.dart`，直接以 **EXIT CODE 254** 编译崩溃，核心输出：
  ```text
  Error: Dart library 'dart:ui' is not available on this platform.
  Detailed import paths:
    win11_b2_verify_worker.dart => package:quiz_master2/data/restore_journal.dart
      => package:quiz_master2/data/file_lifecycle_guard.dart
      => package:flutter/foundation.dart => ... => dart:ui
  ```
  Linux 下 `b2_restore_journal_test.dart` ⑪ 组动态生成的 `journal_worker.dart` 走完全相同的 import 链，必然同款秒崩。
- **影响范围**：Linux `b2_restore_journal_test.dart` ⑪ 组 2 个 SIGKILL 恢复用例 100% 失败；Win11 崩溃恢复 killtest worker 100% 无法启动；所有依赖 `lib/data/` 的纯 Dart CLI 工具均无法编译。
- **建议修法**：① 从 `file_lifecycle_guard.dart` 移除 `package:flutter/foundation.dart` 与 `package:flutter/painting.dart`（日志与图片缓存逐出改为可注入静态回调，如 `onBeforeDeleteEvict` / `onLog`，在 `lib/main.dart` 或 `lib/app.dart` 启动时注入 Flutter 实现），恢复 `lib/data/` 纯 Dart 边界；② 修复 `b2_restore_journal_test.dart:779, 794-812`，收集并输出 `stderr`，监听进程提前退出立即 fail 而非干等 60 秒。
- **与 12-01 评审/决策日志关系**：**新发现（本批 P1-E5 引入的回归），直接推翻 D-267 与 `must-fix-final-report.md` §8 的误判**。

#### P0-N2【B 数据层】P1-C2 恢复逃生口遇到 `JournalCorruptException` 或残留 `restore-journal.json` 时永久死锁，无法恢复 `.qm2backup`
- **文件:行号**：`lib/app.dart:341-368`；`lib/data/db_backup.dart:2387-2403, 3185-3273`
- **现象**：当应用启动阶段 `performStartupRestoreIfNeeded` 因 `restore-journal.json` 损坏或 rollback/snapshot 缺失抛出 `JournalCorruptException` 时，`app.dart:343-355` 会展示 `DatabaseUnopenableScreen` 引导用户选 `.qm2backup` 恢复。但 `restoreBackupOverUnopenableDatabaseImpl`（`db_backup.dart:3204-3249`）只把旧 `quiz-master2.db` 改名隔离，**未隔离数据目录下残留的 `restore-journal.json` / `.bak` / `.tmp`**；随后调用 `importBackupZipIntoImpl` 时，第 `2387-2403` 行一检测到日志文件立刻抛出 `BackupRestoreException('恢复日志损坏，请重启应用完成恢复后再试')` 或 `'上次备份恢复未完成，请重启应用完成恢复后再试'`。用户重启后再次触发 `JournalCorruptException` 回到逃生口，形成无解死循环。
- **证据（源码静态实证，未在真机单独构造损坏日志运行）**：
  - `db_backup.dart:2387-2403`：检测 `store.formalFile / backupFile / tmpFile` 任一存在即抛 `BackupRestoreException` 拒绝恢复；
  - `db_backup.dart:3204-3237`：隔离段仅处理 `dbPath` 及 `-wal`/`-shm`，零代码处理 `RestoreJournalStore` 残留文件；
  - `must-fix-final-report.md:159` 亦承认此组合路径无单测覆盖。
- **影响范围**：所有因恢复日志损坏或中断恢复残留进入 `DatabaseUnopenableScreen` 的用户，只能手工进入 `%LOCALAPPDATA%\quiz-master2` 删除隐藏日志文件。
- **建议修法**：在 `restoreBackupOverUnopenableDatabaseImpl` 隔离阶段，将残留的 `restore-journal.json` / `.bak` / `.tmp` 一并改名隔离（如 `.unopenable-<ts>`），并在恢复失败回滚时连同原 DB 一并放回。
- **与 12-01 评审/决策日志关系**：**新发现**（本批 P1-C2 逃生口新增实现的致命边界遗漏）。

#### P0-N3【K 构建与发布】Fresh Clone 硬构建失败：`pubspec.yaml` 声明的 `assets/models/question/` 目录在 git 中不存在
- **文件:行号**：`pubspec.yaml:95`；`.gitignore:52`；`git ls-files assets/`
- **现象**：`pubspec.yaml:95` 声明了 `- assets/models/question/`，但 `.gitignore:52` 排除 `assets/models/**/*.onnx`，而该子目录下没有任何被 git 跟踪的文件（`assets/models/README.md` 在上级目录，不在 `question/` 内）。因 git 不跟踪空目录，任何干净检出（fresh clone）或 CI 环境下该目录根本不存在，执行 `flutter build windows --release` 将直接因缺失资产目录而构建失败（D-260 `decision-log.md:2510` 亦曾记录 analyze 报缺失资产目录警告）。
- **证据（实测命令确认）**：执行 `git ls-files assets/` 仅输出 4 项：`assets/fonts/NotoSansSC-Regular.ttf`、`assets/fonts/NotoSerifSC[wght].ttf`、`assets/fonts/OFL.txt`、`assets/models/README.md`；`git ls-files assets/models/question/` 返回空。
- **影响范围**：任何 fresh clone 开发者、换机重装或 CI 流水线均无法开箱构建。
- **建议修法**：在 `assets/models/question/` 下提交 `README.md`（写明 `yolo11s-question-v1.onnx` 的文件名、大小与 SHA-256 及获取方式）或 `.gitkeep`，并移除/更新上级过时的 `assets/models/README.md`。
- **与 12-01 评审/决策日志关系**：深化并勘误 12-01 P0-1（12-01 误写“该目录在 git 里只有 README.md”；D-267 只补了运行期缺失提示，未解决 fresh clone 目录缺失导致构建失败的问题）。

---

### 3.2 P1 问题（33 项：功能错误 / 数据一致性 / 崩溃 / 严重体验或性能缺陷）

#### 【A 架构与分层】

##### P1-A1：`stem_correction.dart` 越层直写 Drift，导致接受 OCR 候选时 FSRS 漏重置且丢失 `optionContents`
- **文件:行号**：`lib/modules/ocr/stem_correction.dart:141, 330-355, 416-460`（对比 `lib/data/db_questions.dart:391-396`）
- **现象**：`acceptCandidateStem` 经 `repo.db.db` 直连 Drift 跑手写 `customUpdate` 更新 `ocr_stem`/`question_type`/`content_version + 1`，绕开了 `_upsertQuestionIntoTxn`：① 事务内未调用 `resetFsrsCardForContentChangeInto`，题干/题型变更后 FSRS 卡片停留在旧版本不重置；② 手抄的 `_questionFromRow`（`:416-460`）漏映射 `optionContents` 和 `optionContentsParserVersion`，返回给 Notifier 的对象丢失选项文字，且接受新候选时也未重解析 `option_contents`。
- **证据**：直读 `stem_correction.dart:330-355` 确认无 FSRS 重置调用；`:450-460` 止于 `answerVersion: r.answerVersion`，无 `optionContents` 字段（静态确认，未单跑端到端用例）。
- **影响范围**：整理页与详情页点击“接受识别候选”的所有题目。
- **建议修法**：将该事务写入下沉至 `lib/data/`，复用 `_questionFromDb`、同事务调用 `resetFsrsCardForContentChangeInto` 并同步更新 `option_contents`。
- **与 12-01/决策日志关系**：深化 12-01 P1-A3（首次发现该越层已造成实质数据 Bug）。

##### P1-A2：`Ctrl+K` 命令面板在详情页/模态弹窗/修框器打开时穿透触发，不 pop 栈顶且可触发 `disposed ref` 崩溃
- **文件:行号**：`lib/app.dart:137-178`（对比 `:520, 544`）；`lib/modules/collect/collect_page.dart:338-344`
- **现象**：① `_handleGlobalKey` 不检查当前 `_navigatorKey` 路由栈顶是否有模态弹窗（`BoxEditor`、`ExportConfirmDialog`、确认框等），任意弹窗中按 `Ctrl+K` 均叠开面板；② `CommandPalette.onApply`（`app.dart:164-174`）切 `_route = '/wrongbook'` 时**未调 `_navigatorKey.currentState?.popUntil((r) => r.isFirst)`**，在详情页/薄弱点页按 `Ctrl+K` 跳转后用户仍被困在原详情页看不到跳转结果；③ **崩溃链**：收集页打开 `BoxEditor` → 按 `Ctrl+K` 选查找 → 底层 `CollectPage` 卸载 → 关闭 `BoxEditor` 后 `collect_page.dart:338-344` 未检查 `mounted` 直接访问 `_notifier`（`ref.read`）→ 抛 `Cannot use "ref" after the widget was disposed`。
- **证据**：直读 `app.dart:142-144, 164-174` 与 `collect_page.dart:338-344` 确认（静态确认，未单独写 widget 复现）。
- **影响范围**：所有在详情页、薄弱点页或弹窗内按 `Ctrl+K` 的 Windows 用户。
- **建议修法**：存在阻塞型模态弹窗时 `_handleGlobalKey` 忽略 `Ctrl+K`；`onApply` 补 `_navigatorKey.currentState?.popUntil((r) => r.isFirst)`；`collect_page.dart:338` 补 `if (!mounted) return;`。
- **与 12-01/决策日志关系**：新发现（D-262 ⑧ 仅修了 `pendingSearch` 时序，未修栈顶 pop 与穿透）。

##### P1-A3：P1-C2 恢复屏及搬库期间 `OcrWorker` 未暂停，与隔离/新建库存在文件锁与抢建空库竞态
- **文件:行号**：`lib/app.dart:124-126, 341-368`；`lib/services/ocr_queue.dart:164-248`；`lib/data/database.dart:516-527`；`lib/data/db_backup.dart:3218-3277`；`lib/data/db_storage.dart:299-317`
- **现象**：`QuizMasterApp.initState` 在开库前就启动了 `OcrWorker.ensureStarted()`。进入 `DatabaseUnopenableScreen` 时 `OcrWorker` 仍每 5 秒调 `AppDatabase.instance.db`；在逃生口执行 `dbFile.rename(candidate)`（`:3218`）后至 `openAtImpl(dbPath)`（`:3241`）的间隙，worker 可能抢先看到原路径无文件而新建空库写入单例，或在 Windows 上因并发打开句柄导致 `rename` 失败。搬库流程 `migrateToDirectory` 存在同类竞态。
- **证据**：直读 `app.dart:124-126` 与 `db_backup.dart:3218-3277`（静态确认，真机未验证）。
- **影响范围**：使用 P1-C2 逃生口恢复或在设置页搬迁数据库目录的用户。
- **建议修法**：推迟 `OcrWorker.ensureStarted()` 至 `_onSettingsReady` 首次成功读库之后；恢复逃生口与搬库开始前先 `await OcrWorker.instanceOrNull?.stop()`，完成后重启。
- **与 12-01/决策日志关系**：新发现（针对本批 P1-C2）。

##### P1-A4：`HomeNotifier` 只监听 `recentlyViewed`，从首页“最近查看”进详情删题/改状态返回后已删题残留且计数失步
- **文件:行号**：`lib/state/home_provider.dart:178-184`；`lib/data/db_questions.dart:984-999`
- **现象**：详情页以 `Navigator.push` 压在首页之上，`homeProvider` 保持挂载不会重建。在详情页删除、归档或加入/取消复习后返回首页，`deleteQuestion` 发的是 `{badges, questions, reviewRecords}`，而 `HomeNotifier` 仅订阅 `DataChangeKind.recentlyViewed`，导致左导航角标已变但首页焦点卡、学科计数和“最近查看”里的已删题均不刷新。
- **证据**：直读 `home_provider.dart:178-184` 与 `db_questions.dart:989-998`（静态确认）。
- **影响范围**：所有从首页“最近查看”进入详情页操作后返回首页的用户。
- **建议修法**：让 `HomeNotifier` 监听 `{recentlyViewed, badges, questions, reviewRecords, subjects, settings}`（并与 P1-J1 优化配合避免全表重扫）。
- **与 12-01/决策日志关系**：新发现。

##### P1-A5：全仓分层越界进一步扩大（`services → modules/ocr` 11 处、`collect/home → wrongbook`、`detail → collect` 等）
- **文件:行号**：`lib/services/ocr_queue.dart:66-68`、`lib/services/pdf_export/{export_inventory,ocr_content_snapshot,pdf_export_service}.dart`、`lib/services/word_export/{word_content_builder,word_export_service}.dart`（共 11 处 `services → modules/ocr`）；`lib/modules/{collect/collect_page.dart:17, home/home_page.dart:52}`（→ `wrongbook_page.dart`）；`lib/modules/detail/question_detail_page.dart:59`（→ `collect_page.dart`）；`lib/state/{collect,detail,organize}_notifier.dart`（5 处 `state → modules`）；11 个非生成文件超 2,000 行（含 `question_detail_page.dart` 3,708 行、`db_backup.dart` 3,388 行、`organize_page.dart` 3,174 行、`ocr_figures.dart` 2,423 行等）。
- **现象**：`lib/modules/ocr/` 混放纯域算法与共享 UI，倒逼 `services/` 和 `state/` 反向依赖 `modules/`；部分页面跨模块直连。静态全图循环依赖目前为 0，但改动牵连面大。
- **证据**：全仓 import 扫描与行数统计（静态实测确认）。
- **影响范围**：可维护性与回归风险。
- **建议修法**：把 `question_content`/`ocr_figures`/`question_classifier`/`formula_crop`/`rowDisplayTitle`/`batch_import` 等纯 Dart 逻辑迁入 `lib/services/` 或 `lib/domain/`，把共享 UI 迁入 `lib/widgets/` 或在边界文档中正式登记。
- **与 12-01/决策日志关系**：扩展 12-01 P1-A1/A2/D2/D3（12-01 漏报了 11 处 `services → modules/ocr`、3 处非 OCR 跨模块直连与 2,423 行的 `ocr_figures.dart`）。

---

#### 【B 数据层】

##### P1-B1：在线恢复 v2–v7 旧版本备份后未重跑 FSRS 迁移与选项回填，本次会话复习池全空直至重启
- **文件:行号**：`lib/data/db_backup.dart:1527-1570, 3240-3291`；`lib/state/settings_notifier.dart:181-191`
- **现象**：无论是逃生口（先 `openAtImpl` 空库跑了 0 题迁移，再导入旧备份清表）还是设置页在线恢复，导入 v2–v7 备份后都直接热接管继续运行，未重跑 `migrateFsrsV7ToV8IntoImpl`、`backfillMissingFsrsCardsIntoImpl`、`backfillOptionContentsIntoImpl`、`backfillCollectDoneIntoImpl`。结果 `fsrs_cards` 与 `option_contents` 在本次会话内为空，直到用户完全重启应用。
- **证据**：直读 `db_backup.dart:1527-1570, 3241-3291`（静态确认，未跑专项恢复 v6 备份用例）。
- **影响范围**：任何从 v2–v7 历史备份恢复数据的用户。
- **建议修法**：在 `importBackupJsonIntoImpl` / `importBackupZipIntoImpl` 提交后及逃生口导入成功后，统一调用上述幂等迁移/回填函数。
- **与 12-01/决策日志关系**：新发现。

##### P1-B2：P1-C2 逃生口 Step-3a 新建空库失败回滚时未删半成品库，Windows 上 rename 失败却吞错谎报“原数据库已放回原处”
- **文件:行号**：`lib/data/db_backup.dart:3240-3245`（对比 `:3258-3268`）
- **现象**：`openAtImpl(dbPath)` 若在创建文件之后的 `createTables`/`onBeforeOpen` 阶段抛错，Step-3a catch 分支直接调 `await _restoreQuarantinedDb(dbPath, quarantinedPath)`，既没像 Step-3b 那样先删掉半成品 `dbPath`/`-wal`/`-shm`（导致 Windows `rename` 覆盖失败返回 `false`），又丢弃返回值直接向用户提示“原数据库已放回原处”，连 `quarantinedPath` 路径也不告知。
- **证据**：直读 `db_backup.dart:3240-3245`（静态确认）。
- **影响范围**：Windows 上逃生口新建空库中途失败时的原库找回。
- **建议修法**：先删除半成品 `dbPath`/`-wal`/`-shm`，再检查 `_restoreQuarantinedDb` 返回值，失败时务必在错误文案中完整展示 `quarantinedPath`。
- **与 12-01/决策日志关系**：新发现（本批 P1-C2 落地缺陷）。

##### P1-B3：5 处关键文件删改名绕过 P1-E5 驱逐+重试守门，或于图片卸载前删文件，Windows 仍存 `errno 32 / errno 5` 风险
- **文件:行号**：`lib/data/db_backup.dart:2491`；`lib/data/db_storage.dart:158`；`lib/data/db_orphans.dart:169`；`lib/state/settings_notifier.dart:267`；`lib/state/detail_notifier.dart:1614`
- **现象**：① `db_backup.dart:2491` 恢复切换 `slices/`/`imports/` 用裸 `dest.rename(backup.path)`，无驱逐与重试；② `db_storage.dart:158` 搬库覆盖目录用裸 `dir.rename(backup)`；③ `settings_notifier.dart:267` 删垃圾用 `guard.withLock(() => e.delete())` 绕过 `deleteFileLocked`；④ `db_orphans.dart:169` `_writeTrashManifest` 用 `tmp.renameSync(...)` 覆盖已有 `manifest.json`（Win11 `File.rename` 覆盖已有文件可报 `errno 5`）；⑤ `detail_notifier.dart:1614` `deleteCurrent()` 在 `Image.file` 仍挂载树上时先删切片，live image 句柄未必在 5×200ms 内释放。
- **证据**：直读上述 5 处源码（静态确认，Win11 真机删题仍属未验证项）。
- **影响范围**：Windows 上备份恢复、搬库、孤儿回收站写入、详情页删题。
- **建议修法**：统一改走 `renameFileLocked`/`deleteFileLocked` 与 `atomicReplaceFile`；详情页删题先切换/卸载图片后再移入回收站。
- **与 12-01/决策日志关系**：深化复核 12-01 P1-E5（指出 D 包漏覆盖的 5 个绕过点；原 P2-D4 `export_snapshot.dart:581` 亦确认未动）。

---

#### 【C FSRS 调度】

##### P1-C1：取消加入复习后产生“幽灵到期数/点开始复习无反应”与“批量入口永久无法重加”双连环 Bug
- **文件:行号**：`lib/data/repository.dart:164-193, 199-221, 289-326`；`lib/state/review_notifier.dart:1475-1479, 1710`
- **现象**：按设计取消加入复习只把 `questions.review_joined` 置 `0`、保留 `fsrs_cards` 行以备重加。① `fsrsDueQuestionIds`（`:312-326`）和 `previewNewRelease`（`:289-307`）只过滤 `isArchived`，**不过滤 `!reviewJoined` 和 `!isOrganized`**，导致已取消复习的题仍计入首页/角标/复习页到期数与今日新题额度，但 `_buildDueSessionQuestions`（`review_notifier.dart:1475-1479`）过滤了它们，点“开始复习”筛成空队后静默无反应；② 批量入口调 `joinFsrsPool`（`repository.dart:175-178`），因 `pooled.contains(q.id)` 恒为 `true` 直接 `skipped++`，**永远不会把 `review_joined` 翻回 `true`**，只能逐题进详情页救回。
- **证据**：直读 `repository.dart:168-178, 317-326` 与 `review_notifier.dart:1475-1479`（静态确认）。
- **影响范围**：所有取消过加入复习的用户。
- **建议修法**：`fsrsDueQuestionIds`/`previewNewRelease` 排除集改为 `isArchived || !reviewJoined || !isOrganized`（并过滤已删题孤儿卡）；`joinFsrsPool` 对 `pooled.contains(q.id) && !q.reviewJoined` 翻回 `review_joined = true` 并计入 `added`。
- **与 12-01/决策日志关系**：新发现。

##### P1-C2：FSRS 到期判定“精确毫秒 vs 本地日历日”口径分裂：列表显示「今日到期」，页顶却报“到期 0 道”且禁点开练
- **文件:行号**：`lib/data/review_scheduler.dart:505-518`；`lib/state/review_notifier.dart:413-424, 895-922`；`lib/modules/review/review_page.dart:223-224, 273-277, 425-442`（及上游 `fsrs-2.0.1/lib/fsrs.dart:808`）
- **现象**：`fsrs-2.0.1` 算出的 `card.due = reviewDateTime.add(Duration(days: N))` 完整保留上次复习的时分秒（如昨晚 21:00 复习，今日 21:00 到期）。`getDueQuestions(now)` 按精确时刻判 `!due.isAfter(nowUtc)`，故次日白天 09:00 判为“未到期（到期 0 道、开始复习置灰）”；但 `fsrsListBucketFor`（`review_notifier.dart:413-424`）按本地日历日 `< tomorrowDay` 将同一道题划进 **「今日到期」** 分组，同一屏上下矛盾（且 `fsrsFutureCounts` 也排除了它，导致空态文案说“未到期 0 道”而下方却挂着题）。
- **证据**：直读 `review_scheduler.dart:510`、`review_notifier.dart:413-424` 与 pub cache `fsrs-2.0.1/lib/fsrs.dart:808`（静态确认）。
- **影响范围**：所有在晚间复习、次日白天打开软件的学生用户。
- **建议修法**：将 `getDueQuestions(now)` 统一为本地日历日界口径（`dueLocal.isBefore(tomorrowLocalMidnight)`）或对天级间隔归整到本地当天换日点，使首页、角标、复习队列与列表分桶 100% 同源。
- **与 12-01/决策日志关系**：新发现（直击审核重点 C 的时区/日期边界）。

##### P1-C3：多题复习会话做到最后一道未做题时点“跳过”，同一道题立刻原地重复出现
- **文件:行号**：`lib/state/review_notifier.dart:2407-2462`；`lib/data/review_engine.dart:177-184`
- **现象**：`skipCurrent()` 用 `state.sessionQuestions.where((e) => !e.deferred).length` 计算 `remaining`，但 `deferred` 全仓从未被置 `true`，且已完成题（`0..sessionIndex-1`）仍留在列表中。3 题会话做到第 3 题（最后 1 道未做题）首次点跳过时，`remaining` 错算为 `3`，返回 `SkipAction.toTail`，移出末尾再追加到末尾，导致同一题立刻再次出现。
- **证据**：直读 `review_notifier.dart:2412-2418, 2450-2454`（静态确认）。
- **影响范围**：所有 ≥2 题复习/专项练习会话的最后一题跳过体验。
- **建议修法**：`remaining` 改为 `state.sessionQuestions.length - state.sessionIndex`。
- **与 12-01/决策日志关系**：新发现，违反 M3-9 跳过规则。

---

#### 【D OCR 管线】

##### P1-D1：`hasBalancedLatex` 强制 `()`/`[]` 同类严格配对，误杀全部数学半开区间题（如 `$[0, 1)$`），静默丢弃 OCR 题干/选项/分类
- **文件:行号**：`lib/services/glm_ocr_client.dart:752-799`；`lib/services/ocr_queue.dart:790-809`
- **现象**：`_isBracketBalanced`（`glm_ocr_client.dart:779-796`）定义 `const pairs = {'(': ')', '[': ']', '{': '}'}` 强制严格配对，导致高数/线代/概率中极高频的半开区间 `$[0, 1)$`、`$(-\infty, 2]$`、`$\left[0, +\infty\right)$` 或单侧定界符 `\left(...\right.` 全部返回 `false`。`ocr_queue.dart:790-809` 命中后直接将任务标 `completed` 并 `return`，跳过写 `ocr_stem`、`ocr_figures`、`option_contents` 与自动分类。另 `_extractMathSegments`（`:764`）未跳过转义 `\$`。
- **证据**：直读 `glm_ocr_client.dart:764, 777-799` 与 `ocr_queue.dart:790-809`（静态确认）。
- **影响范围**：面向大学生的核心数学题库（定义域、值域、区间、级数收敛域等高频题型）大面积静默退回原图且无法内容搜索/C 路线文字导出。
- **建议修法**：`_isBracketBalanced` 仅严格校验 `{}` 与 `\left`/`\right` 数量配对（放行 `\left.`/`\right.` 及 `(`/ `[` 与 `)`/`]` 交叉闭合）；`_extractMathSegments` 跳过 `\$`。
- **与 12-01/决策日志关系**：新发现。

##### P1-D2：选项文字编辑器直接将 `$...$` LaTeX 源码外露在 `TextField` 中，且查看态漏传原图兜底
- **文件:行号**：`lib/modules/ocr/option_labels_editor.dart:347-351, 593-625, 643-645`
- **现象**：`_startEditingContent` 直接把含 `$...$` LaTeX 源码的选项文本放进普通 `TextField` 让用户编辑（如 `$\frac{1}{2}$` 直接外露），违背“LaTeX 源码绝不在界面外露”的既定设计；且查看态 `:643-645` 渲染 `QuestionContentRenderer` 未传 `fallbackImage`，公式渲染失败时只出灰色占位无法回退原图。
- **证据**：直读 `option_labels_editor.dart:347-351, 601-616, 643-645`（静态确认）。
- **影响范围**：所有含公式选择题的选项纠错与渲染失败兜底。
- **建议修法**：复用 `StemEditor` 分段编辑机制（文字可改、公式只读胶囊），并在 `AnswerOptionEditor` 透传 `fallbackImage`。
- **与 12-01/决策日志关系**：新发现，违背既有设计原则（D-264 P10 等）。

##### P1-D3：`StemEditor` 编辑含 `TableBlock`（HTML 表格）的题干时直接外露原始 HTML 与 `$...$` LaTeX 源码
- **文件:行号**：`lib/modules/ocr/stem_editor.dart:314-318`
- **现象**：`TableBlock` 进入纠错草稿时直接调 `blocksToMarkdown([block])` 塞进普通 `_DraftText` `TextField`，界面直接呈现 `<table><tr><td>$latex$</td></tr></table>`。
- **证据**：直读 `stem_editor.dart:314-318`（静态确认）。
- **影响范围**：含数据表/真值表/实验表的题目纠错场景。
- **建议修法**：改为结构化单元格编辑（单元格内文字/公式分段处理，不露原始 HTML 与 LaTeX）。
- **与 12-01/决策日志关系**：新发现，违背“LaTeX 源码不外露”原则。

##### P1-D4：`option_contents.dart` 的 `_flattenForScan` 在公式保护前盲跑 `<[^>]*>`，直接吞掉数学不等号选项与跨选项文本
- **文件:行号**：`lib/services/option_contents.dart:101-104, 280-289`
- **现象**：`parseOptionContents` 先调 `_flattenForScan(segment)`（`:287` 无差别执行 `text.replaceAll(RegExp(r'<[^>]*>'), '')`），后做公式区间排除。遇到 `A. $x < 1$ B. $x > 2$` 时，`< 1$ B. $x >` 整段被正则删除变成 `A. $x  2$`，既破坏公式又吃掉选项 B 标记。
- **证据**：直读 `option_contents.dart:101-104, 287`（静态确认）。
- **影响范围**：所有选项中同时含 `<` 和 `>`（不等式/大小比较/向量）的选择题。
- **建议修法**：仅剥离以 `<` + 合法 HTML 标签名或 `/` 开头的标签（或先排除公式区间后再清标签）。
- **与 12-01/决策日志关系**：新发现。

---

#### 【E YOLO 与切图】

##### P1-E1：SR3-10 切片尺寸不符自愈异步回写陈旧快照，存在并发覆盖用户编辑/OCR 写回竞态，且对宽高为 `null` 漏愈
- **文件:行号**：`lib/state/detail_notifier.dart:757, 826-929`
- **现象**：`_healSliceIfNeeded(q)` 在 `load()` 后经 `unawaited` 后台跑 50–300ms 重裁写盘，结束时（`:900-911`）直接拿入口陈旧快照 `q.copyWith(...)` 整行调 `repo.save(updated)`（无重读、无 `SaveToken`），窗口期内用户的收藏/归档/编辑或后台 OCR 落库会被静默覆盖。另 `:827` 要求 `sliceWidth/sliceHeight != null`，缺尺寸列旧行的损坏切片会被跳过。
- **证据**：直读 `detail_notifier.dart:827, 900-911`（静态确认）。
- **影响范围**：触发切片自愈期间的并发操作与缺尺寸列旧数据。
- **建议修法**：仅按 `id` 局部更新 `slice_path`/`slice_width`/`slice_height` 三列（或事务内重读最新行合并三列）；文件丢失/损坏时即使宽高为 `null` 也触发自愈。
- **与 12-01/决策日志关系**：复核任务书重点项 SR3-10 的新发现。

##### P1-E2：SR3-11 损坏页图首帧由无 `errorBuilder` 的 `Image.file` 直接渲染，触发未捕获解码异常
- **文件:行号**：`lib/modules/collect/box_editor.dart:343-374, 1521-1524`
- **现象**：`_loadPageImageSize()` 异步探测页图失败前，首帧 `_pageImageFailed` 为 `false`，画布直接渲染 `Image.file(File(_currentPageImagePath), fit: BoxFit.fill)` 且无 `errorBuilder`，损坏页图会在首帧抛出 Flutter 解码异常（确认详情页重框提交路径 `ReworkOutcome.cropFailed` 本身已正确闭环）。
- **证据**：直读 `box_editor.dart:1521-1524`（静态确认）。
- **影响范围**：打开页图已损坏的修框/重框任务时。
- **建议修法**：为 `:1521` 的 `Image.file` 补充 `errorBuilder`，且在异步探测完成前先显示加载占位。
- **与 12-01/决策日志关系**：复核任务书重点项 SR3-11 的漏网边界。

---

#### 【F 导入与导出】

##### P1-F1：Word 导出 C 路线遇竖长配图先缩高再检 DPI，必抛 `StateError` 整单崩溃
- **文件:行号**：`lib/services/word_export/word_document_builder.dart:75-115`；`lib/services/word_export/word_content_builder.dart:681-710, 785-803`
- **现象**：对于自然高超过 700 pt 但宽度不足 2126 px（快照阶段未下采样）的竖长配图（如 `1000×3500 px`），`word_content_builder.dart:792` 先调 `wordImageSize(bytes)` 把高封顶到 700 pt 并等比缩窄 `widthPt`（240→200 pt），再把缩窄后的 `widthPt` 传进 `addStandaloneImage`；`:689` 随即拿原始像素宽 `1000` 除以缩窄后 `200 pt` 算出有效 DPI = 360 > 315，**直接抛 `StateError` 中止整单导出**。
- **证据**：直读 `word_content_builder.dart:687-703, 792-803`（静态数学推导确认，未单跑该尺寸测试）。
- **影响范围**：所有含竖长配图题目的 Word C 路线导出。
- **建议修法**：触发高度封顶（`wasHeightCapped`）时按最终 `size.widthPt` 对图片字节做 `capPngTo300Dpi` 下采样后再写入并校检。
- **与 12-01/决策日志关系**：新发现。

##### P1-F2：`ExportConfirmSession` 取消确认步后永不收尾（监听泄漏 + 下次导出叠弹 N 个完成框），且后台完成回调漏检 `context.mounted`
- **文件:行号**：`lib/modules/wrongbook/export_confirm.dart:908-964`；`lib/services/pdf_export/export_flow.dart:293-305`
- **现象**：① 打开确认框后 `controller.phase` 进入并停留在 `ExportFlowPhase.preparing`；用户点“取消”关框时 `:921-929` 只判 `idle` 或 `isTerminal`，**漏判 `preparing`**，导致 `_finishOnce()` 永不执行、监听器不断累积在复用的 `_exportController` 上，下次后台导出结束时同时叠弹 N 个“导出完成”弹窗；② `:935` `_onFlowChanged()` 仅判 `context != null` **未检 `context.mounted`**，后台导出期间切离错题本页，导出完成瞬间对已卸载 `context` 调 `showDialog` 直接抛 `FlutterError`。
- **证据**：直读 `export_confirm.dart:921-938`（静态确认）。
- **影响范围**：任何取消过导出确认框或在后台导出时切换页面的用户。
- **建议修法**：`:923` 补 `|| controller.phase == ExportFlowPhase.preparing`；`:935` 补 `&& context.mounted`（失效时改走 `_finishOnce()` 或根 `navigatorKey`）；页面 `dispose` 时清理活跃 session。
- **与 12-01/决策日志关系**：新发现。

##### P1-F3：多页 PDF 未框页保留逻辑（P1-2）在点击“清理已整理”后遗忘已拆页，引发误警并允许重复拆题
- **文件:行号**：`lib/state/collect_notifier.dart:336-346, 1079-1107, 1350-1359`
- **现象**：`splitPagesFor()` 仅靠扫描 `collect_tasks` 中同源 `pendingOrganize`/`done` 子任务来推算“哪些页已拆过”，不查 `questions` 表。当多页 PDF 分批拆题并在中途点过“清理已整理”（删除 `done` 子任务）后，剩余未框页提交时系统会误以为先前已整理页“未框”，反复弹窗挽留并允许用户重复拆出同一页题目。
- **证据**：直读 `collect_notifier.dart:336-346, 1350-1359`（静态确认）。
- **影响范围**：分次拆多页 PDF 且使用过“清理已整理”的用户。
- **建议修法**：`splitPagesFor()` 同步并入 `questions` 表中同 `sourcePath` 的 `sourcePage`（或 `clearDoneTasks` 跳过仍有同源未完成父任务的 `done` 行）。
- **与 12-01/决策日志关系**：复核任务书重点项 P1-2 的新发现。

---

#### 【G 界面与体验】

##### P1-G1：设置页「错题本 → 默认视图（大卡片 / 紧凑列表）」是彻底的死开关（与 P0-6 同类）
- **文件:行号**：`lib/modules/settings/settings_page.dart:1088-1098`；`lib/modules/wrongbook/wrongbook_list.dart:50-51`
- **现象**：D-219 已彻底移除错题本的大卡片/紧凑列表视图切换（恒定只渲染板子行），但设置页仍保留「默认视图：大卡片 / 紧凑列表」分段开关，点击写库却对界面产生零效果。
- **证据**：直读 `settings_page.dart:1088-1098` 与 `wrongbook_list.dart:50-51` 注释。
- **影响范围**：所有在设置页调整错题本视图的用户。
- **建议修法**：按 P0-6 原则从设置页下线该行，同步更新 `settings_page_test.dart`。
- **与 12-01/决策日志关系**：新发现（12-01 评审漏报）。

##### P1-G2：学科管理「封面样式（6 种纹样）+ 封面颜色（7 色）」在 D-256 新书架上失效
- **文件:行号**：`lib/modules/subjects/subjects_page.dart:548-695`；`lib/modules/wrongbook/wrongbook_shelf.dart:41-81`
- **现象**：D-256 替换 12 号双色拼接精装书封后，`coverStyle` 在 `wrongbook/` 零引用，`_Book12Palette.of(s)`（`wrongbook_shelf.dart:69-80`）对数英政写死常量色、对自建学科读 `s.color` 而非 `s.coverColor`。学科管理页的旧版封面预览与 6 样式×7 色设置对错题本书架基本无效。
- **证据**：直读 `wrongbook_shelf.dart:69-80` 与全目录 grep。
- **影响范围**：在学科管理里自定义封面的用户。
- **建议修法**：若 12 号封面为终态，下线失效的样式选择或改为让 12 号封面响应 `coverColor` 并同步更新学科页预览。
- **与 12-01/决策日志关系**：新发现（12-01 漏报）。

##### P1-G3：错题本搜索命中高亮在深色模式下白字印淡黄底，对比度仅 1.07:1（几乎不可读）
- **文件:行号**：`lib/modules/wrongbook/wrongbook_list.dart:527-557`
- **现象**：`_highlightSpans` 写死浅黄底 `Color(0xFFFFF1B8)` 未指定文字色，深色下继承近白字 `#E9EDF3`，搜索命中关键词几乎隐身。
- **证据**：直读 `wrongbook_list.dart:528, 550`。
- **影响范围**：深色模式下在错题本搜索的所有用户。
- **建议修法**：在 `DesignTokens` 增加亮/深两套 `highlightBg`/`highlightInk`（深色可用暗琥珀底 + 浅米字，对比度 > 7:1）。
- **与 12-01/决策日志关系**：新发现。

##### P1-G4：命令面板 `CommandPalette`（`Ctrl+K`）硬编码纯白浅色，无深色模式适配
- **文件:行号**：`lib/widgets/command_palette.dart:344-354, 376, 456, 464, 535, 578`
- **现象**：面板不读 `DesignTokens.of(brightness)`，硬编码 `Colors.white` 等 20 余处浅色字面量，深色主题下弹出刺眼纯白窗口。
- **证据**：直读 `command_palette.dart:344, 376, 456`。
- **影响范围**：深色模式下使用 `Ctrl+K` 的用户。
- **建议修法**：全部改为读取 `DesignTokens.of(Theme.of(context).brightness)`。
- **与 12-01/决策日志关系**：新发现。

##### P1-G5：全仓 6 个页面 20+ 处 `await` 后漏 `mounted` 检查（含 3 处 `_snack` 未守 `mounted`）
- **文件:行号**：`lib/modules/organize/organize_page.dart:608-611, 1471`；`lib/modules/detail/question_detail_page.dart:461-463, 746, 906, 923, 944, 1017, 1127-1142`；`lib/modules/wrongbook/wrongbook_page.dart:669-681, 691, 706`；`lib/modules/settings/settings_page.dart:238, 255, 480, 516, 632, 656-669`；`lib/modules/subjects/subjects_page.dart:150, 209, 229, 255, 278-314`；`lib/modules/collect/collect_page.dart:338-344`
- **现象**：除 12-01 P2-D1 提到的 `organize_page.dart:608` 外，`question_detail_page.dart:461` 与 `wrongbook_page.dart:669` 的 `_snack` 同样未守 `mounted`，且 6 个页面多处异步对话框/文件选择/写库返回后直接调用 `setState`/`_snack`/`ref`，在异步期间切页可抛 deactivated widget 异常。
- **证据**：直读上述文件各行。
- **影响范围**：桌面多步操作中途切换导航页时。
- **建议修法**：所有 `_snack` 首行统一补 `if (!mounted) return;`，所有 `await` 恢复点补齐 `mounted` 守门。
- **与 12-01/决策日志关系**：扩展 12-01 P2-D1（从 1 处扩至 6 页并升为 P1）。

---

#### 【H 测试质量】

##### P1-H1：三大已知 Flake 之 Flake 1 & Flake 3 实锤定位（`b9_3` 20:00 必败；`SR3-11` `FakeAsync` 死锁）
- **文件:行号**：`test/b9_3_review_badge_test.dart:281-288, 331-355, 392` + `lib/app.dart:248-279`；`test/detail_page_test.dart:1943-1952`
- **现象与归因**：
  1. **`b9_3`（测试 + 生产兼有）**：`seedB()` 播 2 道到期题但未关闭提醒/未写今日已提醒日期；本地 20:00–23:59 跑该测试时，`app.dart:248-279` 直接读墙钟 `DateTime.now()` 弹出「该复习了」模态框与全屏 `ModalBarrier`。D-265 只修了等折叠按钮坐标连续两帧不变（弹窗不改变按钮坐标），`:343` `tester.tap` 仍被 `ModalBarrier` 拦截致必败。
  2. **`SR3-11`（纯测试 Bug，FakeAsync 死锁）**：`detail_page_test.dart:1943` 只调 `imageCache.clear()` 漏 `clearLiveImages()`，且 `:1950` 在 `testWidgets`（FakeAsync，**未包 `tester.runAsync`**）里裸写 `await Future<void>.delayed(Duration(milliseconds: 200))`。单跑时文件未被前序用例锁住不进 `catch`（19s 通过）；整文件/全量跑时前序用例留下的 Windows errno 32 触发 `catch` → 假时钟无人 `pump` **永久死锁至 10 分钟超时**。
- **证据（已在本机 Win11 实测复现）**：
  - 本机早 08:48 跑 `b9_3_review_badge_test.dart` 通过（验证了时间依赖）；
  - 本机实跑 `SR3-10 + SR3-11` 子集 19s 通过、`SR2-3 + SR3-10 + SR3-11` 25s 通过；**两次整文件跑 `test/detail_page_test.dart` 均 100% 确定性卡死在 `SR3-11`（第 1 次卡 4m39s+、第 2 次卡 1m30s+ 主动中止）**。
- **影响范围**：晚间跑全量测试必败（`b9_3`）；Win11 跑全量/整文件必卡 10 分钟（`SR3-11`）。
- **建议修法**：`b9_3` `seedB()` 写今日 `lastRecheckReminderDate` 且给 `QuizMasterApp` 注入可选 `clock`；`SR3-11` 补 `clearLiveImages()` 并把 `:1944-1952` 包进 `tester.runAsync`（或使用独立切片文件名 `q1_sr3_11.png`）。
- **与 12-01/决策日志关系**：**彻底查明任务书第 5 节 H 点名的全部三大 Flake（Flake 2 见 P0-N1），修正 D-265 对 `b9_3` 的不完整修复**。

##### P1-H2：必须修批核心改动存在整机接线与文案测试缺口（P1-C2 / P1-H2 / P0-1 / P1-B1）
- **文件:行号**：`lib/app.dart:341-369`；`lib/modules/settings/settings_page.dart:384-386`；`lib/state/collect_notifier.dart:1004`；`lib/modules/collect/box_editor.dart:494, 556, 605`；`lib/modules/collect/collect_page.dart:141-165`
- **现象**：① `QuizMasterApp` 到 `DatabaseUnopenableScreen` 的异常路由及恢复后切回主界面无任何 widget 测试；② P1-H2“备份未加密，请勿外传”两句文案全仓测试 0 命中；③ P0-1 四处 UI/Notifier 消费点无 widget/notifier 用例（仅测了服务层布尔门）；④ P1-B1 未测“有 key 不弹”与多 SnackBar 并发；⑤ 12-01 所报 `main.dart`（165 行）零测、无覆盖率统计、`integration_test/` 50 用例未入全量、GLM OCR 无契约测试均维持未补。另统计确认 Windows 跳过了 5 处静态 `skip:`（6 用例，含写失败与 SIGKILL）+ 大量运行期 `markTestSkipped`（全仓共 28 处）。
- **证据**：全仓测试 grep 实测统计。
- **影响范围**：核心防御代码后续回归不易被测试拦住。
- **建议修法**：补齐上述 4 组轻量 widget/notifier 用例，并在发版前把 `integration_test/` 纳入验收跑法。
- **与 12-01/决策日志关系**：复核 `must-fix-final-report.md` §9 与 12-01 P1-E2/E3/E4/E6。

##### P1-H3：`integration_test/b14_sim_c_m2_test.dart` 残留 `AppDatabase.testDataDirectory = null` 污染真实用户库风险
- **文件:行号**：`integration_test/b14_sim_c_m2_test.dart:283, 419`（对比 `test/flutter_test_config.dart` 与 `lib/data/database.dart:488-503`）
- **现象**：`test/` 下已清净且有 `test/flutter_test_config.dart` 保护；但 `integration_test/` 不受 `test/flutter_test_config.dart` 管辖，且 `b14_sim_c_m2_test.dart:283, 419` 仍直接写 `AppDatabase.testDataDirectory = null;`，同进程跑集成测试可能误开用户真实 `%LOCALAPPDATA%\quiz-master2\quiz-master2.db`（另 `integration_test/b14_sim_b_m1_test.dart:130` 裸用 `Platform.environment['HOME']!` 在 Windows 必空指针崩）。
- **证据**：直读上述文件行号。
- **影响范围**：在本机开发环境中运行 `integration_test/` 时存在误改真实用户库风险。
- **建议修法**：改为调用 `await AppDatabase.resetForTest()`，并为 `integration_test/` 补同款 `flutter_test_config.dart`。
- **与 12-01/决策日志关系**：复核 D-260，揪出集成测试中的两处漏网点。

##### P1-H4：部分测试硬编码 Linux `HOME` 与 `../flutter-test-tmp`，在 Windows 下于仓库内制造异常 `null/` 目录或写到仓库外
- **文件:行号**：`test/b15_m1c_formula_test.dart:48`；`test/b15_{fix_c13_figure_cap,fix_p02_branch_matrix,fix_p03a_restore_lock,fix_p03b_single_read,m1e_load,m1e_service,m4_acceptance}_test.dart`；`test/p5_fsrs_sqlite_test.dart:592`
- **现象**：`b15_m1c_formula_test.dart:48` 写 `'${Platform.environment['HOME']}/workspace/flutter-test-tmp/b15-m1c-formula'`，Windows 上 `HOME` 为 `null`，导致跑测试直接在仓库根目录下创建了真实存在的 `D:\quiz-master2-F\null\workspace\flutter-test-tmp\` 目录！其余 7 个 `b15_*` 文件写 `'${Directory.current.path}/../flutter-test-tmp/...'` 逃逸到仓库父目录 `D:\flutter-test-tmp\`。
- **证据**：实测本机仓库根目录已存在 `D:\quiz-master2-F\null\workspace\flutter-test-tmp`（修改时间 2026-12-03 22:26），直读 `b15_m1c_formula_test.dart:48` 确认。
- **影响范围**：污染 Windows 工作区并带来误提交垃圾目录风险。
- **建议修法**：全部统一改用 `Directory.systemTemp.createTempSync(...)` 并在 `tearDown` 清理。
- **与 12-01/决策日志关系**：新发现（Win11 专属测试卫生缺陷）。

---

#### 【I 安全与隐私】

##### P1-I1：数据库位置迁移目标目录校验不足，存在父/子目录自包含破坏、盘符根崩溃与误删无关 `imports/`/`slices/` 风险
- **文件:行号**：`lib/data/db_storage.dart:51-59, 95-98, 154-161, 195-197`；`lib/data/db_paths.dart:6-18, 186-193`
- **现象**：① `migrateDataFilesImpl` 只校验 `p.equals(src, dst)`，未拒绝 `dst` 在 `src` 内部或 `src` 在 `dst` 内部；② 选盘符根（如 `D:\`）时 `:97` 拼出非法路径 `D:\.D:\.staging-...`；③ `overwrite == true` 时会覆盖并永久删除目标目录里碰巧同名的无关 `imports/`/`slices/`；④ `setCustomDataDirectory` 与读 `db_location.txt` 均未校验 `p.isAbsolute`，绕过了相对路径守卫。
- **证据**：直读 `db_storage.dart:56, 97, 154-161` 与 `db_paths.dart:13-14, 186-193`（静态确认）。
- **影响范围**：设置页修改数据库位置功能。
- **建议修法**：强制校验绝对路径、可写性，拒绝盘符根及 `p.isWithin(src, dst)` / `p.isWithin(dst, src)`，在非空通用目录下自动落入专属 `quiz-master2` 子目录。
- **与 12-01/决策日志关系**：新发现。

##### P1-I2：隐私告知不完整：学科英文自动翻译走 BigModel 第二云端端点，无任何用户告知与独立开关
- **文件:行号**：`lib/modules/settings/settings_page.dart:1410-1416`；`lib/services/glm_subject_translator.dart:58-62, 76-104`
- **现象**：P1-H3 仅在设置页告知“图片将发送至 BigModel 云端识别”；但填写同一个 key 后，新建/重命名学科或打开学科管理页时，学科名也会静默发往 `chat/completions`（`glm-4-flash`），无告知、无开关。
- **证据**：直读 `settings_page.dart:1411` 与 `glm_subject_translator.dart:58-60`。
- **影响范围**：填写 BigModel API Key 且自定义学科名的用户。
- **建议修法**：文案改为“图片（OCR）与学科名（自动英文翻译）将发送至 BigModel 云端”，按需增加独立开关。
- **与 12-01/决策日志关系**：补充 12-01 P1-H3 与 P2-H3。

##### P1-I3：Android Manifest 未禁 `allowBackup` + `flutter_secure_storage` 默认配置（叠加明文库云备份与密钥解密失败风险）
- **文件:行号**：`lib/services/ocr_key_store.dart:33-34`；`android/app/src/main/AndroidManifest.xml:5-8`
- **现象**：`AndroidManifest.xml` 未设 `android:allowBackup="false"`（默认 `true`），Android 自动云备份既会上云明文 SQLite 库，又会导致 `flutter_secure_storage` 换机/重装后因 KeyStore 密钥不随迁而解密异常。
- **证据**：直读两文件。
- **影响范围**：未来 Android 发布后的隐私保护与 API Key 可用性（Windows 不受 `allowBackup` 影响）。
- **建议修法**：显式设 `android:allowBackup="false"` 并给 `OcrKeyStore` 增加解密失败自愈。
- **与 12-01/决策日志关系**：补充 12-01 P1-H1 与 P2-H2。

---

#### 【J 性能与规模】

##### P1-J1：首页 + 角标刷新合计触发 8 次 `questions` 全表扫描（含 `ocr_raw`），且 `repository.dart:326` 存在 $O(N^2 \log N)$ 排序退化
- **文件:行号**：`lib/state/home_provider.dart:178-184, 202-248`；`lib/state/badge_counts_provider.dart:107-136`；`lib/data/repository.dart:289-364, 465-482`
- **现象**：`HomeProvider.load()` 展开触发 4 次全表扫 `questions` + 2 次全扫 `fsrs_cards`；`BadgeCountsNotifier` 再触发 4 次全表扫；每次点首页“最近查看”再全套重跑一遍。更严重的是 `repository.dart:326`：`..sort((a, b) => due.indexOf(a).compareTo(due.indexOf(b)))` 在排序比较器内对列表线性 `indexOf`，复杂度 $O(N^2 \log N)$（2,000 到期题即约 2,000 万次比较）。
- **证据**：直读 `repository.dart:323-326` 等（静态确认，未压测 2,000 题库）。
- **影响范围**：上千题后首页加载、返回刷新及每次写操作角标更新。
- **建议修法**：`:326` 改为线性遍历 `due` 过滤 `!archivedIds.contains(id)`（$O(N)$）；计数改 SQL `GROUP BY` / 轻量列投影；`recentlyViewed` 仅局部刷新最近查看列表。
- **与 12-01/决策日志关系**：大幅深化 12-01 P1-G2，新增 $O(N^2 \log N)$ 退化发现。

##### P1-J2：学习报告 `ReportState._stats` 为无缓存 getter，单次 `build()` 重复计算 `6 + 学科数` 次全量统计
- **文件:行号**：`lib/state/report_provider.dart:265-369`；`lib/modules/report/report_page.dart:175-177, 241-243, 324, 432`
- **现象**：`ReportState._stats` 每次被 7 个 getter 访问都从头跑一遍完整 `computeReportStats()`，其中 `report_page.dart:324` 还在学科循环中访问 `answeredBySubject`，5 个学科时每帧 `build()` 重算 11 遍全量统计；`:432` `weakStats(group)` 再逐弱点行线性扫全部 `attempts`（$O(\text{弱点数} \times \text{作答数})$）。（注：旧版 `load()` 逐题 N+1 `reviewHistory` 查询已随 FSRS 迁移消除。）
- **证据**：直读 `report_provider.dart:265-271, 310-369` 与 `report_page.dart:324, 432`（静态确认）。
- **影响范围**：千题 + 上万次作答记录时学习报告页任何交互明显掉帧。
- **建议修法**：在 `ReportState` 构建/切范围时一次性缓存 `ReportStats` 并预建 `questionId -> attempts` 映射；`load()` 6 路串行改 `Future.wait`。
- **与 12-01/决策日志关系**：新发现。

##### P1-J3：`CommandPalette._load()` 每次按 `Ctrl+K` 跑上百次全库 `filteredAll()` + 排序
- **文件:行号**：`lib/widgets/command_palette.dart:163-316`；`lib/state/wrongbook_notifier.dart:1067-1095`
- **现象**：按 `Ctrl+K` 后，面板对每个我的查找/文件夹/错因/知识点/标签/试卷（通常 80–200 项）逐一调 `countQuestionsForConditions`，每次都新建状态并执行完整的全库遍历 + 排序，且多读了一份已废弃的 `causeRecords()`。
- **证据**：直读 `command_palette.dart:196-315` 与 `wrongbook_notifier.dart:1094`（静态确认）。
- **影响范围**：3,000 题时每次按 `Ctrl+K` 在 UI 线程卡顿数秒。
- **建议修法**：单遍扫描 `questions` 一次累计全部单维计数表（$O(Q)$），仅对“我的查找”执行不排序的 `count`。
- **与 12-01/决策日志关系**：新发现。

##### P1-J4：冷启动 `backfillOptionContentsIntoImpl` 对全部非选择题永久重复全量解析 `ocr_raw` + `splitStem`
- **文件:行号**：`lib/data/db_schema.dart:82-99`；`lib/data/db_option_contents.dart:24-54`
- **现象**：每次开库查询 `option_contents IS NULL AND ocr_raw IS NOT NULL`。解答题、填空题及非 `autoSplit` 题的 `option_contents` 永远为 `NULL`，导致每次冷启动都在主 Isolate 反复读取全部此类题的 `ocr_raw` 大 JSON 并重跑 `splitStem` 后跳过不写库。
- **证据**：直读 `db_option_contents.dart:25-39`（静态确认）。
- **影响范围**：含上千道解答/填空题的大库，每次冷启动白耗数秒与大量内存。
- **建议修法**：对已检查且无需选项的题写入 `option_contents_parser_version` 哨兵值，或在 `WHERE` 加上 `option_contents_parser_version IS NULL`。
- **与 12-01/决策日志关系**：大幅深化 12-01 P2-G2 并升级为 P1。

##### P1-J5：错题本全量加载 + `searchHaystack` 嵌套线性查找 + `questions` 缺核心索引
- **文件:行号**：`lib/state/wrongbook_notifier.dart:542-597, 599-748`；`lib/data/db_questions.dart:13-21`；`lib/data/db_schema.dart:191-223, 323-325`
- **现象**：确认 12-01 P1-G1 / P2-G1 / P2-G6 仍未改（整表读含 `ocr_raw` + 内存分页 + 缺学科/归档/时间索引）；且新发现 `searchHaystack(q)` 内部对文件夹/试卷/知识点/学科均做 `List.firstWhere` 线性扫描，每次按键叠加为 $O(Q \times (F + E + K))$。
- **证据**：直读 `wrongbook_notifier.dart:546, 554, 561`。
- **影响范围**：千题以上错题本列表打开与搜索输入流畅度。
- **建议修法**：先做 Map 索引 + 缓存 `searchHaystack`；中期改 SQL 分页 + 列表投影列 + 复合索引。
- **与 12-01/决策日志关系**：确认 12-01 P1-G1/P2-G1/P2-G6 未变并补充嵌套扫描根因。

##### P1-J6：详情页切题全扫 `questions` + 2 次全扫 `attempts`；UI 线程同步读 50MB PDF；导入无视 `sourceHash` 重算全盘 SHA-256
- **文件:行号**：`lib/state/detail_notifier.dart:957-958, 1012`；`lib/state/collect_notifier.dart:915-923`；`lib/services/import_service.dart:196-243`
- **现象**：① 详情页每看/切 1 题扫 1 次全 `questions` + 2 次全 `attempts`；② `collect_notifier.dart:917` 用 `file.readAsBytesSync().take(4096)` 在 UI 线程同步把最高 50MB 完整 PDF 读进内存再截 4KB（且漏判 trailer 在尾部的加密 PDF）；③ `import_service.dart:196` 忽略 schema v3 已落库的 `collect_tasks.source_hash`，每次导入重读磁盘全量历史原文件算 SHA-256。
- **证据**：直读上述三处源码（静态确认）。
- **影响范围**：大库切题、大 PDF 导入冻结、历史导入增多后的去重耗时。
- **建议修法**：详情页按 `questionId` 查 attempts；加密检查改异步 `RandomAccessFile` 读头尾各 8KB；去重优先用 `task.sourceHash`。
- **与 12-01/决策日志关系**：三项均为 12-01 漏报的新发现。

##### P1-J7：大图裁剪/导出增强全分辨率解码与主 Isolate 栅格化现状未变
- **文件:行号**：`lib/services/pdf_export/image_enhancer.dart:214-279`；`lib/services/page_image_pipeline.dart:221-299`；`lib/services/pdf_export/pdf_export_service.dart:769-825`
- **现象**：确认 12-01 P1-G3～G6 及 P2-G4 均未修改（60MP 切片全分辨率解码瞬时 ~240MB RGBA、C 路线公式栅格化与分页规划在主 Isolate、80–150 Mpx 软警告无内存探针、`imageCache` 未显式设上限）。
- **证据**：直读上述行号（未压测真实内存峰值）。
- **影响范围**：低内存机器处理超大图导入或公式密集型大批量导出时的卡顿/OOM 风险。
- **建议修法**：同 12-01 P1-G3～G6 建议，复用 `_decodeScaled`、为 `imageCache` 设字节上限。
- **与 12-01/决策日志关系**：确认 12-01 P1-G3～G6、P2-G4 现状未变。

---

#### 【K 构建与发布】

##### P1-K1：`quiz-master2.iss` 安装包强制管理员权限、全英文向导且缺模型存在性门禁；工作区生成物未忽略
- **文件:行号**：`quiz-master2.iss:6, 24, 33, 36, 47, 53`；`.gitignore`
- **现象**：① `:36` 写死 `PrivilegesRequired=admin` + `{autopf}`，普通非管理员账号无法安装（而数据本就存在 `%LOCALAPPDATA%`）；② `:47` 仅配置 `english` 语言包，中文软件弹出纯英文向导；③ 无打包前校验 `yolo11s-question-v1.onnx` 是否在位的门禁，易误发无自动切题的阉割安装包；④ `:6` 注释指引运行 `git checkout -- pubspec.lock` 易误丢合法锁文件改动；⑤ `Output/`（内含过期 2026-11-17 的 48.4MB `Setup.exe`）、`win11-fail-log.txt`（含本机用户名路径）未入 `.gitignore`。
- **证据**：直读 `quiz-master2.iss` 与 `.gitignore`，核查 `Output/` 实况（另已核实 `Release/` 目录下仅有一份 `.onnx`，无双份打包问题）。
- **影响范围**：对外分发 Windows 安装包的用户体验与工作区卫生。
- **建议修法**：改为 `PrivilegesRequired=lowest` + `PrivilegesRequiredOverridesAllowed=dialog`；补充中文安装语言；加打包前检查脚本校验模型资产；将 `Output/`、`win11-fail-log.txt`、`null/` 加入 `.gitignore`。
- **与 12-01/决策日志关系**：新发现（12-01 未审 `quiz-master2.iss`）。

> **Fresh Clone 复现构建完整缺项清单（角度 K 专项要求）**：
> 1. **Flutter/Dart SDK**：需手动安装精确版本 `Flutter 3.47.9 / Dart 3.13.7`（无 `.fvm`/版本 pin，`pubspec.yaml` 仅下界约束）；勿跑新版 `dart format`。
> 2. **`assets/models/question/` 目录与 38MB 模型（硬阻塞，P0-N3）**：git 中目录不存在，需手动建目录并放入 `yolo11s-question-v1.onnx`（38,432,570 字节）。
> 3. **字体文件澄清**：`NotoSansSC-Regular.ttf`（10.6MB）与 `NotoSerifSC[wght].ttf`（25.1MB）**实际已在 git 中**，无需手动放置（`pubspec.yaml:105-106` 注释已过时误导）。
> 4. **VS C++ 工具链隐藏依赖**：Visual Studio 必须勾选 **C++ ATL 组件**（`flutter_secure_storage_windows` 强依赖，仅 `ocr_key_store.dart:11` 注释提及，README 漏写）与 NuGet。
> 5. **首次构建必须联网**：`super_clipboard ^0.9.1`（无 Rust 时拉预编译二进制）与 `pdfrx_engine ^0.9.2`（native assets hook 下载 `pdfium.dll`）均需联网；需保留 `pubspec.lock`。
> 6. **打包与 CI**：需另装 Inno Setup 6；仓内无 `.github/workflows/` CI 看守。

---

#### 【L 文档与可维护性】

##### P1-L1：`docs/代码地图.md` 经必须修批更新后仍残留 15+ 处明确错误与文内自相矛盾
- **文件:行号**：`docs/代码地图.md:41-51, 88, 97, 101, 109-129, 234-240, 266-267, 308, 570, 576-577, 600-601, 620, 701, 715-734, 755-960, 1068-1271`
- **现象**：① `:88` 写演示库 v1、`:308` 写 v2（实际已是 v8）；② `:97` 写 `lib/` 共 2.96 万行（实际非生成 92,568 行，差超 3 倍）；③ `:101` 写 `main.dart` 只有 5 行（实为 165 行）；④ `:41-51` 漏 15 个核心依赖、`:109-119` 表格说 15 个 part 却只列 10 个、漏 `lib/services/pdf_export`/`word_export`/`glm_ocr_client`/`ocr_queue`/`modules/ocr`；⑤ `:266-267` `resetForTest()` 仍写置 null（违 D-260）；⑥ `:570` 写 `repo.syncCauseRecords()`（已删）、`:576-577` 点图行为自相矛盾；⑦ `:600` 错题本大卡片/紧凑列表、`:620` 详情默认全折、`:701` 封面 6 样式×7 色、`:715` 设置五组（实为六组）、`:721` 到期提醒开关（P0-6 已删）、`:729` 清除演示数据（早删）、`:734` `onSettingsChanged`（已删）全过时；⑧ §5 Dart 速成代码例大面积引用已删符号（`CauseRecord.solvedCount`/`lastCheck`/`causeRecords()`/`_settings`）；⑨ `:1068, 1268` 仍写“不打包字体”；`:1113` 丢了 `### 加一页` 标题；`:1148` 改表手册仍教改 `_toRow/_fromRow`；⑩ `:1226` 仍写“默认不显示已掌握”；`:1236-1237` 仍写 YOLO 失败回退 `box-q1` 与紧邻 `:1238-1240` 自相矛盾；`:1270-1271` 仍写“不要动 `quiz-master2-F`，工作目录是 `quiz-master2-UI`”。
- **证据**：逐行对照 `docs/代码地图.md` 与当前代码实证。
- **影响范围**：新人或 AI 接手第一站，读完仍会被多处错误指令误导。
- **建议修法**：不再打局部补丁，按当前代码整体清扫 §4–§8 并配脚本校验文档引用的文件路径。
- **与 12-01/决策日志关系**：直接复核 12-01 P0-2 / P0-3 / P1-I3 与 D-267（证明 A 包未修干净）。

##### P1-L2：`README.md`、`docs/CODEBUDDY.md`、`docs/四方分工.md`、`assets/models/README.md` 均与当前基线及 D-267 直接冲突
- **文件:行号**：`README.md:15-24, 50-92`；`docs/CODEBUDDY.md:10, 13-14, 47-54, 88`；`docs/四方分工.md:5-8, 61-68`；`assets/models/README.md:1-9`
- **现象**：① `README.md` 漏 15 个核心依赖、把已删的 `badge_notifier.dart` 列为现存文件、完全漏列 `lib/state/`、`drift/`、`modules/ocr/`、导出与 OCR 服务，仍写 D-23“第 2 层逻辑保留”（已被 D-24 推翻）；② `CODEBUDDY.md` 与 `四方分工.md` 均停留在旧分支 `copy-review` / `46ccac7` / D-266，引用**仓内不存在的文件 `docs/独立评审-20261201.md`**，且均写“Android 上线在即 / 修 Android 门槛 Top 5”，与 **D-267“Android 继续推迟”** 正面冲突；③ `assets/models/README.md` 仍教放 `assets/models/best.onnx` 并称缺失走整页占位框。
- **证据**：直读上述 4 份文档与 `docs/` 目录列表。
- **影响范围**：AI（CodeBuddy 等）与新人读完直接拿到错误基线与错误当前阶段目标。
- **建议修法**：统一同步至当前 `ui-replication` 与 D-267 基线，删断链、重写 `README.md` 与 `assets/models/question/README.md`。
- **与 12-01/决策日志关系**：复核 12-01 P1-I1/I2/I4/I5 与 D-267。

##### P1-L3：`docs/quiz-master2-mo-kuai-bian-jie-hua-fen.md` 全文停留在早期 v2 初稿时代
- **文件:行号**：`docs/quiz-master2-mo-kuai-bian-jie-hua-fen.md:2-3, 17, 40, 53-61, 136-170, 191, 203-220`
- **现象**：仍写学科管理与设置“未确认”、错题本“466px 大卡片/紧凑列表且不提供导出打印”、收集/整理“不做 OCR”、复习“错因治愈 2 次 + 7 天复查”、报告三数旧口径，未登记 `ocr` 与 `lib/state/`。
- **证据**：直读全文。
- **影响范围**：新人按其 §九自检清单会与现行代码处处冲突。
- **建议修法**：顶部标明“历史初期设计归档”，或按现行 FSRS + OCR + 导出 + Riverpod 重写。
- **与 12-01/决策日志关系**：补充 12-01 P1-A1。

---

### 3.3 P2 问题（18 项：优化 / 边界硬化 / 文案 / 卫生）

| 编号 | 角度 | 文件:行号 | 现象与证据 | 影响范围 | 建议修法 | 与 12-01/决策关系 |
|---|---|---|---|---|---|---|
| **P2-A1** | A 架构 | `lib/app.dart:8-20, 36, 111, 494-545`; `lib/modules/settings/settings_page.dart:89, 774-779`; `lib/state/{home,badge_counts}_provider.dart`; 8 处页内嵌套 `ProviderScope` | 8 页嵌套 `ProviderScope` 与根 `repositoryProvider` 并存双 `QuestionRepository` 实例；`SettingsPage.build()` 字符串比对 `_s` 并直接覆写 `_greetingController.text` 会冲掉未保存问候语草稿；`home_provider` 与 `badge_counts_provider` 派生状态仍两处并存；`_goSettings`/`_goReview` 互不清对方深链参数与 `_pendingPaletteSearch`；`app.dart` 存 13 处 `../` 导入。 | 维护复杂度与问候语草稿偶发丢失 | 去掉 8 页嵌套 `ProviderScope`；`SettingsPage` 仅在 `greeting` 真变更时同步 controller；抽 `_resetRouteArgs()` | 延续 12-01 P1-A4/P2-A2/D8 与 D-35，新增草稿覆盖 |
| **P2-B1** | B 数据 | `lib/data/db_backup.dart:103-111, 193-195, 217-260, 270-405, 664-683, 1439-1440, 1541` | **恢复主键校验专项**：已按每表真实主键校验（未硬编码 `id`），但缺批内主键/UNIQUE 查重（导入 `INSERT OR REPLACE` 会静默覆盖）；`_requiredBackupColumns` 对 `fsrs_migration_log` 为空集、对 `fsrs_cards`/`fsrs_events` 仅查 1 列；`ocr_figures` 漏检 JSON 与路径穿越；v2–v7 备份若夹带 `fsrs_*` 会绕过校验被写入；`_rowLabel` 报错对非 `id/key` 主键表显示 `?`。 | 篡改/半损坏备份绕过预览校验 | 补齐 NOT NULL 必填列、表内查重、`ocr_figures` 校验与全表校验 | 专项核查新发现 |
| **P2-B2** | B 数据 | `lib/state/organize_notifier.dart:1560-1697`; `wrongbook_notifier.dart:1961-2025, 2254-2323`; `repository.dart:164-193`; `collect_notifier.dart:1350-1359` | 整理页 4 个批量操作（其中 2 个循环内无 `try/catch`）、`reorderFolder`、批量入池/取消复习、`clearDoneTasks` 仍逐题循环未进单事务；`joinFsrsPool` 建卡与翻标志分两步（原 P2-C1）。 | 异常中断时留半批状态 | 复用 `updateQuestionsBatch` 并合并为单事务 | P1-C1 覆盖外路径 / 原 P2-C1 |
| **P2-C1** | C FSRS | `lib/state/detail_notifier.dart:1660-1666`; `lib/data/db_fsrs.dart:199, 790`; `lib/state/review_notifier.dart:1341-1352, 1686-1696` | 详情页加入复习先发事件再 `unawaited` 建卡存瞬时竞态；`markEventProcessed` 硬编码 `question_id=''` / `kind='review_answer'` 致迁移重放事件审计列失真；暂停期间队首删题后恢复 `sessionIndex` 偏移且未恢复 `sumSkipped`/`sumDeferred`。 | 瞬时刷新、迁移审计可读性、断点恢复统计 | 建卡后补发事件；补 `questionId`/`kind` 参数；按删题数修正偏移 | 新发现 |
| **P2-D1** | D OCR | `lib/services/pdf_export/ocr_content_snapshot.dart:503-510`; `lib/modules/wrongbook/wrongbook_list.dart:32-39` | 导出内容块解析异常时回退 `[TextBlock(assembled)]` 会在 PDF/Word 外露 `$...$`；`stripLatexForRow` 对未闭合 `$` 残留裸 `\frac` 命令且未清 HTML 标签。 | 极少数异常题导出与列表摘要显示 | 异常分支判不可印/原图降级；`stripLatexForRow` 补 HTML 与残余命令清理 | 新发现 |
| **P2-D2** | D OCR | `lib/services/glm_ocr_client.dart:610-612`; `lib/data/db_ocr_jobs.dart:192-218` | `usage['total_tokens'] as int?` 遇浮点（如 `123.0`）抛 `TypeError`；`requeueApiKeyInvalidIntoImpl` 重排任务未清零 `attemptCount`，历史已满 4 次时换新 key 遇单次抖动即无重试失败。 | 网关兼容与换 key 恢复韧性 | 改 `(as num?)?.toInt()`；重排时重置 `attemptCount = 0` | 复核 D 包 P1-03 新发现 |
| **P2-E1** | E YOLO | `lib/services/yolo_onnx_service.dart:95-110, 141-144, 214-239, 289-310`; `box_editor.dart:1086` | `_modelMissing = false` 仅在建会话成功后清零而非 `rootBundle.load` 成功后；`DetectionResult` 未带 `modelMissing` 字段，缺模型并发页图损坏会误弹模型缺失提示；`resetModelMissingHintForTest()` 缺 `@visibleForTesting` 且不清 `_modelMissing`；`box_editor.dart:1086` 横幅漏写“右键”。 | 边界提示准确度与测试隔离 | `load` 成功即清标志；`DetectionResult` 带精确原因；补“右键” | P0-1 落地细化 |
| **P2-E2** | E YOLO | `lib/state/collect_notifier.dart:1227, 1286`; `lib/services/yolo_onnx_service.dart:303` | 拆题失败提示把原始 `$e` 拼进用户文案（违 D-264 P15）；`OrtSessionOptions()` 创建后未 `.release()` 存在轻微原生对象泄漏。 | 文案规范与原生内存卫生 | 去掉 `（$e）` 仅记日志；`OrtSessionOptions` 放 `try/finally` 释放 | 对照 D-264 P15 新发现 |
| **P2-F1** | F 导入导出 | `lib/services/pdf_export/atomic_file_writer.dart:134, 149-153`; `lib/services/import_service.dart:133, 435-759`; `pdf_render_service.dart:83, 122, 147` | 导出另存为覆盖同名文件用 `tempFile.rename` 而非 `atomicReplaceFile`（Win11 覆盖可能报 `errno 5`）；`storageUsageBreakdown()` 漏计 `figures/` 目录；导入/渲染多处向用户透出原始 `$e`。 | Win11 覆盖保存可靠性、2GB 统计口径、报错文案 | 接入 `atomicReplaceFile`；计入 `figures/`；去底层异常外露 | 新发现 / 对照 D-264 P15 |
| **P2-G1** | G 界面文案 | `box_editor.dart:1266-1279`; `option_labels_editor.dart:678-686`; `question_detail_page.dart:2121-2128, 2589-2602`; `collect_page.dart:830-837`; `widgets.dart:889-893`; `review_page.dart:1642-1647` | 全仓补检出 **7 处** 不在 `must-fix-final-report.md` §10 已列 6 项内的常驻说明类灰色小字（含与 §10 #5 紧邻漏列的 `question_detail_page.dart:2597`）。 | 与 11-27 文案走查令一致性 | 纳入第五节待定清单交 Meng 统一裁决去留 | 补充 12-01 P1-F1/P2-F1~F4 |
| **P2-G2** | G 界面文案 | `lib/modules/collect/collect_page.dart:125-147, 157-165, 205-215` | 混合拖入“文件夹+文件”时 `clearSnackBars()` 会瞬间顶掉文件夹提示；`_hintNoOcrKeyOnce` 异步返回较慢时会反清用户的即时操作报错；同句混用 `OCR key` 与 `BigModel API Key`；静态标志 `_noOcrKeyHintShown` 影响测试隔离。 | 收集页提示体验 | 轻提示不反向 clear 业务报错；统一术语；状态移入 Provider | 复核 P1-B1 落地细节 |
| **P2-G3** | G 界面体验 | `lib/modules/settings/settings_page.dart:1009` | 设置页「复习」分组第一行残留 `_row('加入方式', const SizedBox.shrink())`，页面渲染出一个右侧全空的孤立加粗标签。 | 设置页视觉破损 | 删除第 `1009` 行 | 新发现 |
| **P2-G4** | G 界面主题 | `lib/app.dart:329-334, 352-367`; `lib/main.dart:96-160`; `lib/widgets/database_unopenable_screen.dart:192-195`; `wrongbook_list.dart:405, 463-489`; `weak_point_list_page.dart:193, 200, 427`; `review_page.dart:2132, 2144`; `question_detail_page.dart:1483-1488, 1916` | 恢复屏与启动错误屏用裸 `MaterialApp`（无项目主题/深色适配、错误消息无红字）；4 处“已在复习”暗绿 `#0B7A55` 在深色表面对比度仅 2.65:1；状态胶囊硬编码浅粉彩底；列表（灰）与详情（黄）对「未加入复习」配色矛盾；详情页 `_subjectBadge` 未走 `DesignTokens.subjectColor`。 | 深色视觉一致性与对比度 | 统一接入项目主题与 `DesignTokens` 语义色，对齐列表/详情状态色 | 新发现（含本批恢复屏） |
| **P2-G5** | G 文案交互 | `lib/modules/review/review_page.dart:898-905`; `lib/modules/home/home_page.dart:104-109`; `lib/modules/wrongbook/wrongbook_list.dart:1728, 1749-1753`; `wrongbook_notifier.dart:2306`; `export_confirm.dart:505-512, 540` | ① 复习页向用户外露技术缩写 `FSRS：$fsrsLabel`；② 首页备份失败横幅不论真实原因一律写死“磁盘空间不足”；③ 错题本批量栏空列表时「复习 ▾」仍可点开且「取消加入复习」错读通用选择集而非 `reviewEffectiveIds()`；④ 导出确认框改自定义文件名时下方「答案版：…」预览不实时更新。 | 文案准确度与批量/导出交互细节 | 去技术缩写；备份横幅改实话；修正批量菜单启用条件与选择集；文件名输入框补 `onChanged` | 复核 12-01 P2-F5 + 新发现 |
| **P2-G6** | G 桌面特性 | `windows/runner/main.cpp:29`; `windows/runner/win32_window.cpp:177-222, 275-288`; `lib/widgets/command_palette.dart:132-160, 408` | Windows 窗口未处理 `WM_GETMINMAXINFO` 无最小尺寸保护（拖窄即溢出）；原生标题写死 `quiz_master2`（下划线）且不随应用内主题切深浅；命令面板 `↑/↓` 不自动滚动跟随、不支持 `numpadEnter`、未判 `composing.isValid` 可能抢夺中文 IME 回车上屏。 | Windows 桌面观感与键盘/中文输入法体验 | 设最小窗宽 960×640；改标题连字符；命令面板补 IME 守门、小键盘回车与 `ensureVisible` | 新发现 |
| **P2-H1** | H 测试隔离 | `lib/services/pdf_export/pdf_font.dart:61-63`; `lib/widgets/command_palette.dart:38`; `lib/services/yolo_onnx_service.dart:105-192`; `lib/data/file_lifecycle_guard.dart:69`; `test/flutter_test_config.dart:1-30` | `PdfExportFont.debugResetCache()` 漏清 `_cachedBytes = null`；`CommandPalette.isOpen` 无测试重置入口（测试中途抛错未 `dispose` 会锁死后续 `Ctrl+K`）；多处进程级静态态未统一复位；`test/flutter_test_config.dart` 未在 `finally` 清理临时目录（每次全量在 `%TEMP%` 留 244 个目录）。 | 跨测试顺序依赖与临时目录堆积 | 补清 `_cachedBytes` 与 `CommandPalette.resetForTest()`，纳入统一复位与清理 | 深化 12-01 测试隔离审计 |
| **P2-I1** | I 安全 | `lib/services/pdf_export/export_filename.dart:49-71`; `lib/services/pdf_export/pdf_delivery.dart:319-320` | `validateExportFileName` 未拦截 Windows 保留设备名（`CON`/`PRN`/`AUX`/`NUL`/`COM1-9`/`LPT1-9`）与控制字符；`deliverAndroid` 未在服务层二次校验文件名不含路径分隔符。 | Windows 极端文件名写盘失败 / 纵深防御 | 补保留名与控制字符校验；交付层补 `p.basename` 断言 | 新发现 |
| **P2-K1** | K 构建发布 | `pubspec.yaml:5`; `lib/data/database.dart:222`; `settings_page.dart:1469`; `quiz-master2.iss:24`; `windows/runner/Runner.rc:63-100`; `docs/decision-log.md` | 版本号在 5 处分散硬编码；Windows 无 Authenticode 签名（触发 SmartScreen）；`decision-log.md` 仍存 8 处缺号（D-154、D-163~169）、2 组重号（D-104 正反两版、D-247 补记）、2 处乱序（L841 D-92、L1816 D-104 修订），顶部缺“现行有效口径索引表”。 | 发版易漏改版本号、历史决策检索困难 | 发版统一注入版本；决策日志顶部补“现行口径速查索引”（不改旧号） | 延续 12-01 P0-4/P1-I8/P2-I1~I5 |

> **说明（与 12-01 P2 已确认但未再展开的既有项）**：12-01 评审中 P1-D1（空 catch 缺集中日志出口）、P1-I6（`design_tokens.dart` 与 `app_theme.dart` 双份色值源）、P1-I9（无 CI）、P1-I10（依赖 caret 仅靠 lockfile）、P2-B2/B3（YOLO 60s 不取消原生推理、`crossClassIouThreshold` 死参数）、P2-C3/C4/C6（`run_id` 无唯一约束、无 `SaveToken` 写覆盖、删卡吞错）、P2-D2/D3/D4/D5/D6（报错字面量散落、JSON 解码复制 6 处、`export_snapshot` 绕守门、配额探测 fail-open、`reviewCured*` 死常量）经抽检仍维持原状，此处不重复刷屏。

---

## 四、Android 就绪度差距清单（角度 M，只列清单、不给修法）

> 按 D-267，Android 端继续推迟，不计入本次必须修范围。以下以“Android 正式上线”为标准，整合 12-01 复核结果与本轮新检出的缺口，按 P0 / P1 / P2 列出。

### Android P0（上线阻断 / 核心不可用，共 8 项）

1. **【复核未修｜12-01 P0-4】发布签名与商店基础元数据缺失**：`android/app/build.gradle.kts:36` release 仍用 debug keystore、无正式 keystore/AAB；`applicationId` 含大写 `com.ZhiCuoBen.quizmaster2`；`pubspec.yaml:5` 仍 `0.1.0+1`；`AndroidManifest.xml:6` `android:label` 仍 `quiz_master2`；默认 Flutter 模板图标、无自适应图标；残留空目录 `com/example/quiz_master2`。
2. **【复核未修｜12-01 P0-5】D-253 修复后从未真机复验**：唯一一次小米 14 实测以启动 errno 30 失败告终，当前无可用 APK 与真机能进首页及全链路实证。
3. **【复核未修｜12-01 P0-7 + 新增】无手机端导航、小屏适配与 `SafeArea` 安全区适配**：左导航 216px（折叠 64px）常驻，无 `BottomNavigationBar`/`NavigationBar` 与窄屏分支（`organizeGridBreakpoint = 1102`）；全仓 **0 处 `SafeArea`**，刘海/挖孔/手势条区域内容直接被遮挡。
4. **【复核未修｜12-01 P0-8】无相机拍照入口与权限声明**：无 `image_picker`/`camera` 依赖，Manifest 无 `CAMERA`/`READ_MEDIA_IMAGES` 权限，仅 `FilePicker` 翻文件系统。
5. **【本轮新发现】`FilePicker.platform.saveFile` 未传 `bytes` 导致 Android 备份导出与详情存图崩溃/失效**：`lib/modules/settings/settings_page.dart:362-375` 与 `lib/services/question_export_service.dart:94-110` 在 `file_picker 8.3.7` 下未传 `bytes` 即调用 `saveFile()`（移动端强制要求传 `bytes` 否则抛 `ArgumentError`）。
6. **【本轮新发现】修框编辑器触屏交互死锁**：`lib/modules/collect/box_editor.dart:1357-1362, 1558-1587` 对非鼠标指针一律锁滚动并直接画框，无双指缩放/双指平移，放大后既无法平移又极易误画框。
7. **【本轮新发现】Android 系统返回键 / 侧滑返回手势缺失**：全仓仅详情页有 1 处 `PopScope`（`question_detail_page.dart:1193`）；错题本三层、复习全屏会话、整理队列 `OverlayEntry` 及 8 个顶层 `_route` 均未拦截系统返回，按返回直接退回桌面。
8. **【本轮新发现】PDF/Word 导出落盘实落应用私有目录，且改数据库位置不兼容 Scoped Storage**：`lib/services/pdf_export/pdf_delivery.dart:302-330` 用 `getDownloadsDirectory()` 实际落入 `Android/data/<包名>/files/Download`（用户文件管理器不可见且卸载即删）；`settings_page.dart:530-535` 改库位置用 `dart:io` 直写外部目录在 Android 10+ Scoped Storage 下无权限。

### Android P1（高风险体验/稳定性缺口，共 9 项）

1. **【复核未修｜12-01 P0-6 移动端】无系统本地通知与权限**：缺 `flutter_local_notifications`/WorkManager，Manifest 无 `POST_NOTIFICATIONS`/`RECEIVE_BOOT_COMPLETED`。
2. **【复核未修｜12-01 P1-J1】无系统分享接收**：Manifest 无 `ACTION_SEND`/`SEND_MULTIPLE`，无法从微信/QQ 直接分享图片进错题本。
3. **【复核未修｜12-01 P1-J2】后台 OCR 轮询无系统保活**：`OcrWorker` 应用内 `Future.delayed(5s)` 轮询，切后台/杀进程即停。
4. **【复核未修｜12-01 P1-J3】桌面专属交互在移动端为死代码**：无条件集成 `desktop_drop`、`super_clipboard` 图片复制、桌面打开目录逻辑。
5. **【复核未修｜12-01 P1-J4】OS 单实例文件锁为桌面语义**：`lib/main.dart:47-70` 拿不到锁直接全屏 `exit(0)`/`exit(1)`，移动端分屏/异常重启存在误伤风险。
6. **【复核未修｜12-01 P1-J5 + 体积量化】无多 ABI / AAB 配置且包体过大**：单架构已需携带 38.4MB YOLO 模型 + 35.7MB 两套 Noto 字体 + ORT/PDFium `.so` + Flutter 引擎，单 ABI 超 100MB。
7. **【本轮新发现】`AndroidManifest.xml` 未设 `android:allowBackup="false"`**：明文 DB 自动云备份 + `flutter_secure_storage` 换机/重装后 KeyStore 解密失败。
8. **【本轮新发现】原生依赖实机可用性与移动端 OOM 风险未验证**：ORT 1.15.1 / PDFium 在 Android 各 ABI 下的加载与耗时未测；60MP 裁剪解码（~240MB RGBA）与 200MB 备份整包 `readAsBytes()` 在移动端高危 OOM。
9. **【本轮新发现】固定宽控件在 360–412dp 竖屏直接水平溢出**：`settings_page.dart:974, 1141, 1273, 1364`（`width: 400/460/320 * scale`）与 `command_palette.dart:365`（`width: 620`）在手机竖屏必然 `RenderFlex overflow`，叠加软键盘弹出体验恶化。

### Android P2（可后置打磨，共 4 项）

1. **【复核未修｜12-01 P2-J1】** 数据仅存应用内部存储，卸载即永久丢失，无自动备份。
2. **【复核未修｜12-01 P2-J2】** `lib/data/journal_ffi.dart:252-297` 父目录 `fsyncParentDir` 在 Android 上为 no-op。
3. **【复核未修｜12-01 P2-J3】** 无移动端交互与视觉基线（唯一视觉基准为桌面 HTML 原型）。
4. **【本轮新发现】** `android/app/build.gradle.kts:32-38` 未开启 R8 混淆/资源压缩，且 Gradle 9.3.1 / AGP 9.1.0 / Kotlin 2.4.0 版本较激进需实机兼容验证。

---

## 五、待定事项（仅记录，不替项目负责人裁决）

### 5.1 既有待定事项（沿用 `must-fix-final-report.md` §10 及任务书第 6 节）
1. **E 包灰色说明小字既有 6 项**（是否删除）：
   - `stem_editor.dart:1016`「配图已删除，以下为整题原图」；
   - `review_page.dart` 提交前条件提示「先点选一个选项/正确错误，才能提交答案。」；
   - `box_editor.dart` 底部动态状态行 `_foot`；
   - `report_page.dart`「按作答次数计 / 按题数计」单位小字与 `rangeNote` / 样本量行；
   - `question_detail_page.dart:2583` 保留文字答案提示；
   - 整理页防丢答案警告（`answerPendingRecheck` 提示语是否按原文恢复）。
   - **本轮补充（P2-G1）**：另检出 7 处未列入上述 6 项的常驻说明小字（`box_editor.dart:1269`、`option_labels_editor.dart:681`、`question_detail_page.dart:2597` 与 `:2123`、`collect_page.dart:831`、`widgets.dart:890`、`review_page.dart:1643`），建议并入同一批裁决。
2. **B 包 P1-C1 既有 4 项**（是否统一改单事务/调整交互）：
   - `batchJoinReviewSelected` / `batchJoinReviewAll` / `batchCancelReviewBatch`；
   - `reorderFolder` 逐文件夹保存循环；
   - 批量保存失败后是否保留勾选（现清空勾选）；
   - `batchMoveOut`/`batchFavorite` 无需写库题计入 `okN` 的文案口径。
   - **本轮补充（P2-B2）**：整理页 4 个批量操作同样未进单事务，可与上述一并定夺。
3. **Win11 真机人工验收三项（本次仍未在真机界面交互验证）**：
   - 真实界面删题/重框时 Windows `errno 32` 是否彻底不再出现（注意 P1-B3 仍发现 5 处绕过点与 `detail_notifier.dart:1614` 卸载前删图时序风险）；
   - 真实损坏数据库启动弹出 `DatabaseUnopenableScreen` 及系统文件选择器恢复全流程（注意先修 P0-N2 与 P1-B2）；
   - 模型移除后，真机收集页/修框器三条路径是否严格每会话只提示一次及 P1-B1 有无 key 实际表现。
4. **「该复习了」20:00 应用内弹窗去留**：已知已定方案 B（接受现状保留）。本报告仅做事实更正——`recheck_reminder.dart` 并非死文件，`app.dart:234-295` 每天 20:00 后仍在弹该窗且设置页已无关闭开关；建议至少给测试注入时钟以解决 `b9_3` 晚 8 点必败（P1-H1）。
5. **12-01 遗留待定项**：错题本封面题数是否另起一处显示；命令面板占位是否与错题本大搜索框统一。

### 5.2 本轮新发现待定事项
1. **学科管理「错题本封面样式/封面颜色」去留（P1-G2）**：12 号精装封面（D-256）是彻底废弃自定义样式/颜色，还是让 12 号封面支持自定义主色并同步更新预览？
2. **FSRS「今日到期」统一口径（P1-C2）**：统一为按本地日历日 00:00（或凌晨 4:00 换日）即视为今日可复习，还是在列表里把“今天稍晚才到点”的题归入「未到期」？
3. **工作区未追踪文件处置**：`test/b2_win11_restore_verify_test.dart` 与 `tool/win11_b2_verify_worker.dart` 是否正式纳入仓库作为 Win11 恢复验证资产；旧遗留文件 `TRIAGE.md`、`win11-fail-log.txt`、`Output/`、`null/` 及 7 个旧 `test/fixtures/` 散落图片是否清理。

---

## 六、附录：统计数字与实测命令记录

### 6.1 代码库规模快照（2026-12-04，`060cb7a0`）

| 指标 | 实测数值 | 说明 |
|---|---|---|
| `lib/` Dart 文件 / 行数（全部） | **153 文件 / 107,806 行** | 含生成文件 `quiz_database.g.dart`（15,238 行） |
| `lib/` Dart 文件 / 行数（去生成文件） | **152 文件 / 92,568 行** | `docs/代码地图.md:97` 仍误写 2.96 万行 |
| `test/` Dart 文件 / 行数 | **245 文件 / 114,962 行** | git 跟踪 244 个 + 本地未追踪 `b2_win11_restore_verify_test.dart` 1 个 |
| `test/` 用例调用点（`test` / `testWidgets`） | **3,421 处** | 静态 `skip:` 6 处（7 用例），运行期 `markTestSkipped` 28 处 |
| `integration_test/` 文件 / 行数 / 用例调用点 | **5 文件 / 4,338 行 / 50 处** | 不在日常 `flutter test` 范围内；含 3 处 `markTestSkipped` |
| `lib/` 超 2,000 行非生成文件 | **11 个** | 最长 `question_detail_page.dart` 3,708 行、`db_backup.dart` 3,388 行 |
| `lib/` TODO / FIXME / XXX | **2 / 0 / 0** | `settings_page.dart:40`（提醒延期）、`yolo_onnx_service.dart:398`（D-23 二层） |
| 静态循环依赖（`lib/` 全图 DFS） | **0 处** | — |
| 敏感密钥扫描（全部 git 跟踪文本文件） | **0 命中** | 未发现 API Key / Token / 私钥 |
| 对外 HTTP 出站调用点（`lib/`） | **2 处** | 均为 BigModel HTTPS（`layout_parsing`、`chat/completions`） |
| SQLite Schema 版本 / 物理表 / Drift 注册表 / 备份表 | **v8 / 20 / 16 / 19** | `saved_searches` 按 D-218 不进 `backupTables` |

### 6.2 本次审核实际执行过的命令与结果

> 注：未运行耗时约 30 分钟的整套 244 文件全量 `flutter test`（因此未跑到的单文件标记为未在本轮重跑），而是针对性地运行了全量静态分析、全量 Windows Release 构建、必须修批全部新增测试、三大已知 Flake 实跑复现、核心 FSRS/OCR/导出/Win11 恢复套件及纯 Dart worker 编译复现。

| # | 执行命令 | 结果 | 关键观测与证据 |
|---|---|---|---|
| 1 | `git rev-parse HEAD; git branch --show-current; flutter --version` | ✅ 通过 | `060cb7a042f5d99febd78e78a0d024ac21ab4a70` / `ui-replication` / Flutter `3.47.9` / Dart `3.13.7` |
| 2 | 备份并核对 `%LOCALAPPDATA%\quiz-master2\quiz-master2.db` | ✅ 通过 | 实为 `user_version = 8`、40 道题（`demo_questions = 0`）；测试前/中/后 MD5 均为 `049EEEBC05BBBD683E244002A60F3DA6` |
| 3 | `flutter analyze` | ✅ 通过（150.7s） | `No issues found!` |
| 4 | `flutter test --concurrency=1 --reporter expanded test/p1_c1_batch_transaction_test.dart test/p1_c2_database_unopenable_test.dart test/p1_e5_delete_evict_retry_test.dart test/yolo_onnx_service_test.dart test/b25_yolo_probe_test.dart` | ✅ 通过（15s，+50） | 必须修批三组新测试全过；Win11 真 ORT `1.15.1` + 38.4MB YOLO 推理 6 步全通（输出 `[1][5][33600]`） |
| 5 | `flutter test --concurrency=1 --reporter expanded test/b9_3_review_badge_test.dart test/b2_restore_journal_test.dart test/detail_page_test.dart ...` | ❌ 卡死于 `SR3-11`（4m39s+ 后手动中止） | `b9_3` 在 08:48 通过；`b2_restore_journal` +43 ~2（2 项 Linux SIGKILL 跳过）；`detail_page_test` 确定性卡死在 `SR3-11` |
| 6 | `flutter test --concurrency=1 --timeout=35s --reporter expanded test/detail_page_test.dart` | ❌ 再次卡死于 `SR3-11`（1m30s+ 后手动中止） | 2/2 确定性复现整文件跑必卡死在 `SR3-11`（坐实 `:1950` FakeAsync 死锁） |
| 7 | `flutter test --concurrency=1 --reporter expanded test/detail_page_test.dart --plain-name "SR3-11"` 及 `--name "SR[23]-[13]"` | ✅ 通过（19s +2 / 25s +3） | 证明小范围单跑不触发前置文件锁时不进 `:1950` 死锁，完全解释“单跑 18s 过、全量 10 分钟超时”现象 |
| 8 | `flutter test --concurrency=1 --reporter expanded test/settings_page_test.dart test/collect_page_test.dart test/b5_p2_collect_test.dart` | ✅ 通过（1m28s，+112） | P0-6 下线入口、P1-H3、P1-B1、SR-P2-22 回归全部通过 |
| 9 | `flutter test --concurrency=1 --reporter expanded test/p1_review_scheduler_test.dart test/p5_fsrs_sqlite_test.dart test/b13_ocr_queue_test.dart test/b13_ocr_client_test.dart test/b18_p2_mutual_exclusion_test.dart test/b16_word_guard_test.dart test/b2_win11_restore_verify_test.dart` | ✅ 通过（13s，+102 ~1） | 核心 FSRS 权重/迁移、OCR 队列/客户端、导出互斥/guard、Win11 恢复验证（非 worker 部分）全过 |
| 10 | `dart run tool/win11_b2_verify_worker.dart` | ❌ 崩溃（**EXIT 254**） | `Error: Dart library 'dart:ui' is not available on this platform`（路径 `restore_journal.dart => file_lifecycle_guard.dart => package:flutter/foundation.dart => dart:ui`），**实锤 P0-N1** |
| 11 | `flutter build windows --release` | ✅ 通过（63.0s） | 干净产出 `build\windows\x64\runner\Release\quiz_master2.exe`，`git status` 零跟踪文件改动；确认全部原生 DLL 与单份 `.onnx` 资产齐全 |

### 6.3 未验证项（如实标明）
- 全量 244 个测试文件的单次完整串行重跑及 `integration_test/` 50 个用例（未在本轮执行）；
- 界面交互级真机手点验收（Win11 真实窗口删题 errno 32、真损坏库弹窗恢复、移走 `.onnx` 后真机实测缺失提示、Word 真实打开检验 `w:position` 公式基线对齐与页码估算误差）；
- 1,000～5,000 道题真实大库压测与内存峰值采集（性能瓶颈 P1-J1～J7 均为精确代码路径与复杂度静态推导）；
- GLM-OCR / GLM 学科翻译真实云端网络调用；
- Android 真机编译与安装验证（本机无 Android SDK）。
