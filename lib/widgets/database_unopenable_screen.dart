import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/database.dart';
import '../data/drift/quiz_database.dart';

/// P1-C2：数据库打不开时的应用内逃生口（恢复屏）。
///
/// 出现条件：开库迁移/补建失败、库文件损坏等导致数据库打不开，
/// 应用进不去、设置页的备份恢复入口也用不上的情况（见
/// [DatabaseOpenException]）。本屏不碰打不开的数据库，只做两件事：
/// ① 把错误文案讲清（请用备份恢复，不要删库；user_version 已是 8 时
/// 旧版应用也打不开）；② 让用户选一个 .qm2backup 备份文件恢复——
/// 恢复前打不开的库先改名移到一旁保存，绝不删除（见
/// [AppDatabase.restoreBackupOverUnopenableDatabase]）；恢复成功后
/// 点“进入应用”直接进主界面，不用重启。
/// [pickBackupPath] / [performRestore] 仅供测试注入，生产用默认实现
/// （FilePicker 选文件 + 真实恢复）。
class DatabaseUnopenableScreen extends StatefulWidget {
  const DatabaseUnopenableScreen({
    super.key,
    required this.error,
    required this.onRetry,
    required this.onRestored,
    required this.onExit,
    this.pickBackupPath,
    this.performRestore,
  });

  final DatabaseOpenException error;

  /// “重试打开数据库”：调用方重开数据库（成功后本屏随即消失）。
  final VoidCallback onRetry;

  /// 恢复成功后点“进入应用”：调用方重读设置、回到主界面。
  final VoidCallback onRestored;

  /// “知道了，退出”：调用方退出进程。
  final VoidCallback onExit;

  final Future<String?> Function()? pickBackupPath;

  final Future<({QuizDatabase db, String? quarantinedPath, List<String> warnings})>
  Function({required List<int>? zipBytes, required Map<String, dynamic>? jsonData})?
  performRestore;

  @override
  State<DatabaseUnopenableScreen> createState() =>
      _DatabaseUnopenableScreenState();
}

class _DatabaseUnopenableScreenState extends State<DatabaseUnopenableScreen> {
  bool _busy = false;
  bool _restored = false;
  String? _status;
  String? _quarantinedPath;

  Future<String?> _defaultPickBackupPath() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择备份文件',
      type: FileType.custom,
      allowedExtensions: ['json', 'qm2backup'],
    );
    return result?.files.single.path;
  }

  Future<({QuizDatabase db, String? quarantinedPath, List<String> warnings})>
  _defaultPerformRestore({
    required List<int>? zipBytes,
    required Map<String, dynamic>? jsonData,
  }) => AppDatabase.restoreBackupOverUnopenableDatabase(
    dbPath: widget.error.dbPath,
    zipBytes: zipBytes,
    jsonData: jsonData,
  );

  Future<void> _restore() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final path = await (widget.pickBackupPath ?? _defaultPickBackupPath)();
      if (path == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final file = File(path);
      final size = await file.length();
      if (size > maxBackupFileBytes) {
        throw BackupRestoreException(
          '备份文件超过 200MB 上限（当前 ${(size / 1024 / 1024).toStringAsFixed(1)}MB），'
          '请先减少题目/图片后重新备份',
        );
      }
      final bytes = await file.readAsBytes();
      final parsed = AppDatabase.parseBackupBytesForRestore(bytes);
      final questions = parsed.data['questions'];
      final count = questions is List ? questions.length : 0;
      final fileName = path.split(Platform.pathSeparator).last;
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: const Text('用这个备份恢复吗？'),
          content: Text(
            '将用备份「$fileName」（$count 道题）恢复。\n'
            '打不开的数据库不会被删除，会先移到一旁保存。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dctx).pop(true),
              child: const Text('确认恢复'),
            ),
          ],
        ),
      );
      if (confirmed != true) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final result =
          await (widget.performRestore ?? _defaultPerformRestore)(
            zipBytes: parsed.zipBytes,
            jsonData: parsed.zipBytes == null ? parsed.data : null,
          );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _restored = true;
        _quarantinedPath = result.quarantinedPath;
        _status = result.warnings.isEmpty
            ? '恢复成功。'
            : '恢复成功，但有 ${result.warnings.length} 条提醒：${result.warnings.join('；')}';
      });
    } on BackupRestoreException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = e.message;
        });
      }
    } on FormatException {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '这个文件不是 quiz-master2 的备份，恢复不了';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '恢复失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '数据库打不开',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  Text(widget.error.message),
                  const SizedBox(height: 12),
                  SelectableText('数据库位置：${widget.error.dbPath}'),
                  if (_quarantinedPath != null) ...[
                    const SizedBox(height: 8),
                    SelectableText('打不开的数据库已移到：$_quarantinedPath'),
                  ],
                  if (_status != null) ...[
                    const SizedBox(height: 12),
                    Text(_status!),
                  ],
                  const SizedBox(height: 24),
                  if (_busy) ...[
                    const CircularProgressIndicator(),
                    const SizedBox(height: 12),
                    const Text('正在恢复…'),
                    const SizedBox(height: 12),
                  ],
                  if (_restored)
                    FilledButton(
                      onPressed: widget.onRestored,
                      child: const Text('进入应用'),
                    )
                  else ...[
                    FilledButton(
                      onPressed: _busy ? null : _restore,
                      child: const Text('选择备份文件并恢复'),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: _busy ? null : widget.onRetry,
                      child: const Text('重试打开数据库'),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextButton(
                    onPressed: _busy ? null : widget.onExit,
                    child: const Text('知道了，退出'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
