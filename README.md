# quiz-master2 v2 — Flutter + SQLite

Windows 个人智能错题本（大学个人用），1:1 复刻主预览
`quiz-master2-quan-xin-she-ji-yu-lan` 的 9 个页面。

## 从 0 重写（v2，2026-11-12）

旧项目 `~/workspace/quiz-master2-F/` 已完整备份到
`~/workspace/quiz-master2-F-old-20261112/`（不动）。本目录是全新项目，
9 个模块按当前预览定稿重写，不 patch 旧代码。

## 环境

- Flutter 3.47.9 / Dart 3.13.7（锁定）
- 核心依赖：`drift ^2.35.4` + `sqlite3 ^3.5.2` + `ffi ^2.1.0`、
  `flutter_riverpod ^3.4.3`、`path ^1.9.1`、`file_picker ^8.0.0`、
  `super_clipboard ^0.9.1`、`onnxruntime ^1.4.1`、`pdfrx_engine ^0.9.2`、
  `flutter_math_fork ^0.7.4`、`desktop_drop ^0.8.4`、`crypto ^3.0.8`、
  `fsrs 2.0.1`、`flutter_secure_storage ^10.3.4`、`image ^4.13.1`、
  `pdf ^3.13.1`、`docx_creator ^1.4.0`、`share_plus ^12.0.2`、
  `path_provider ^2.1.6`、`open_filex ^5.0.0`；开发依赖：`flutter_lints ^5.0.0`、
  `archive ^4.7.1`、`drift_dev ^2.35.3`、`build_runner ^2.7.1`
- 构建前置条件：Windows 构建需 Visual Studio（含 C++ 桌面开发 / ATL 组件）
  与 NuGet；首次编译 `pdfrx_engine` 与 `super_clipboard` 需联网拉取原生二进制
- 内置字体：`assets/fonts/NotoSansSC-Regular.ttf`（PDF 导出内嵌）、
  `assets/fonts/NotoSerifSC[wght].ttf`（错题本书 12 号封面学科名）及
  `assets/fonts/OFL.txt`
- YOLO 第 1 层已接真模型：`lib/services/yolo_onnx_service.dart`
  加载 `assets/models/question/yolo11s-question-v1.onnx`，
  letterbox 预处理 → CHW float32 输入 → OrtSession 推理 →
  解码 + NMS；二层区域识别已移除（B8-2），仅保留第 1 层切题。
  注意：自动切题依赖本地手动放置的模型文件
  （`assets/models/question/yolo11s-question-v1.onnx`，约 38MB，不在
  git 仓库里），仓库检出后默认不可用，只能手动框选；模型缺失时收集页
  每会话提示一次，不静默回退。

## 运行（Linux 验证）

```sh
flutter pub get
flutter analyze
flutter build linux --release
```

Windows（用户电脑 Win11）：

```sh
flutter pub get
flutter analyze
flutter run -d windows
flutter build windows --release
```

数据库 `quiz-master2.db` 在 `%LOCALAPPDATA%\quiz-master2`；
Linux 验证时在 `~/.local/share/quiz-master2/`。

## 结构

```
lib/
  main.dart            入口
  app.dart             外壳：左导航 + 9 路由
  theme/app_theme.dart 年轻学习伙伴感（亮色 / 深色冷灰）
  models/models.dart   学科/错因/题目/文件夹/设置等模型
  data/
    database.dart      SQLite（schema v8，20 张表，链式迁移 2→8，见代码地图 §3）
                       拆分后只剩入口 + 15 个 part 文件
                       db_paths / db_schema / db_storage / db_codec /
                       db_questions / db_option_contents / db_catalog /
                       db_collect / db_orphans / db_settings /
                       db_recently_viewed / db_ocr_jobs / db_saved_searches /
                       db_backup / db_fsrs（实现见代码地图 §2）
    repository.dart        各页共用查询口径（含轻量 SQL 聚合）
    data_change_events.dart  数据变更事件总线（纯 Dart）
    file_lifecycle_guard.dart 文件删改名互斥锁与缓存逐出钩子（纯 Dart）
    drift/                 Drift 表定义（20 张表）与生成文件
    demo_data.dart         演示试卷/知识点树种子（新库不预置演示题）
  state/                   Riverpod 3.x 状态层（11 个 Notifier / Provider）
  services/
    yolo_onnx_service.dart  YOLO 第 1 层（真模型，见上；第 2 层已按 B8-2 移除）
    import_service.dart     PDF/JPG/PNG 导入（PDF 50MB/20 页、图片 20MB）
    pdf_render_service.dart PDF 按页渲染（pdfrx_engine / PDFium）
    page_image_pipeline.dart 框坐标变换、按框裁剪、EXIF 归一化
    glm_ocr_client.dart     BigModel GLM OCR 客户端
    ocr_queue.dart          OCR 后台持久化队列与工作器
    option_contents.dart / stem_splitter.dart / stem_correction.dart /
    question_content.dart / ocr_figures.dart / figure_files.dart /
    question_classifier.dart / formula_crop.dart / batch_import.dart
                            OCR 解析、题干纠错与纯 Dart 领域算法（D-268 收口）
    pdf_export/ & word_export/  PDF 与 Word 组卷导出服务
    recheck_reminder.dart   应用内到期复习提醒
    zip_archive.dart        备份/恢复用最小 ZIP 读写（纯 Dart）
  widgets/
    widgets.dart            整题切片 / 小伙伴形象 / 纸纹微点
    uikit.dart              公共组件库（R1，取自视觉基准 HTML）
    app_shell.dart          应用外壳 · 左导航（R2，纯展示组件）
    command_palette.dart    全局 Ctrl+K 命令面板（适配深/浅色）
    database_unopenable_screen.dart  数据库异常逃生恢复屏（P1-C2）
  modules/
    home/ collect/ organize/ wrongbook/ detail/
    review/ report/ subjects/ settings/ ocr/
    （Batch 4 拆分：collect/ 下入口 collect_page.dart + box_editor.dart
    修框编辑器 + collect_widgets.dart；wrongbook/ 下入口
    wrongbook_page.dart + wrongbook_shelf / wrongbook_directory /
    wrongbook_list / wrongbook_cover / wrongbook_widgets；
    ocr/ 保留界面编辑器及纯 Dart 算法 export 兼容垫片；详见代码地图 §2）
```

## 决策日志

见 `docs/decision-log.md`（v2 从 D-00 起重新记）。
