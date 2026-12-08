// Win11 真机验证（B2 完整恢复验证）辅助程序：killtest 循环 worker + 故障注入探针。
//
// 纯 Dart（不 import flutter），直接调仓库真实代码
// （lib/data/restore_journal.dart / lib/data/journal_ffi.dart），
// 不重新实现协议逻辑。
//
// 用法（在仓库根目录下，flutter pub get 之后）：
//   dart tool/win11_b2_verify_worker.dart loop <工作目录>
//   dart tool/win11_b2_verify_worker.dart check <工作目录>
//   dart tool/win11_b2_verify_worker.dart locktest <工作目录>
//   dart tool/win11_b2_verify_worker.dart fsyncprobe <工作目录>
//
// 结果写进环境变量 B2_VERIFY_RESULT 指定的结果文件（未指定则只打印）。
// 只在传入的工作目录（%TEMP% 下）写文件，不碰真实演示库，不联网。
//
// 各模式：
// - loop：循环调真实 RestoreJournalStore.updateStage（真实 ReplaceFileW），
//   直到被 taskkill 杀掉；把 pid 写进 worker.pid、就绪写进 ready.txt、
//   最新版本号写进 version.txt（供 bat 读）。
// - check：杀进程后调真实 locateAndRecover，核查正式日志是否完整
//   （非旧即新、无半截 JSON），写 [7/8] 结论。
// - locktest：锁住文件再调真实 atomicReplaceFile，记录实际 Win32 错误码
//   （1175/1176/1177 未必能靠锁文件逼出来，逼不出为预期，布局模拟在
//   flutter 测试 [3/8] 里覆盖）；写 [3/8 证据] 行。
// - fsyncprobe：只用 GENERIC_READ 打开目录句柄 + FlushFileBuffers，
//   记录错误码（上轮实测报 5；真实代码用 GENERIC_READ|GENERIC_WRITE，
//   见 flutter 测试 [4/8]）；写 [4/8 证据] 行。仅 Windows 有意义，
//   非 Windows 直接记 SKIP。

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:quiz_master2/data/journal_ffi.dart';
import 'package:quiz_master2/data/restore_journal.dart';

// ---------- 结果记录 ----------

void record(String line) {
  stdout.writeln(line);
  final out = Platform.environment['B2_VERIFY_RESULT'];
  if (out != null && out.isNotEmpty) {
    File(out).writeAsStringSync('$line\n', mode: FileMode.append);
  }
}

// ---------- Windows FFI（仅 locktest / fsyncprobe 用；照抄上轮已验证的绑定） ----------

const int _genericRead = 0x80000000;
const int _fileShareRead = 0x00000001;
const int _fileShareWrite = 0x00000002;
const int _fileShareDelete = 0x00000004;
const int _openExisting = 3;
const int _fileFlagBackupSemantics = 0x02000000;
const int _invalidHandleValue = -1;

typedef _CreateFileWNative = IntPtr Function(
  Pointer<Utf16> lpFileName,
  Uint32 dwDesiredAccess,
  Uint32 dwShareMode,
  Pointer<Void> lpSecurityAttributes,
  Uint32 dwCreationDisposition,
  Uint32 dwFlagsAndAttributes,
  IntPtr hTemplateFile,
);
typedef _CreateFileWDart = int Function(
  Pointer<Utf16> lpFileName,
  int dwDesiredAccess,
  int dwShareMode,
  Pointer<Void> lpSecurityAttributes,
  int dwCreationDisposition,
  int dwFlagsAndAttributes,
  int hTemplateFile,
);

typedef _FlushFileBuffersNative = Int32 Function(IntPtr hFile);
typedef _FlushFileBuffersDart = int Function(int hFile);

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

class _Kernel32 {
  _Kernel32._(this.createFile, this.flushFileBuffers, this.closeHandle,
      this.getLastError);

  factory _Kernel32.load() {
    final lib = DynamicLibrary.open('kernel32.dll');
    return _Kernel32._(
      lib.lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW'),
      lib.lookupFunction<_FlushFileBuffersNative, _FlushFileBuffersDart>(
          'FlushFileBuffers'),
      lib.lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle'),
      lib.lookupFunction<_GetLastErrorNative, _GetLastErrorDart>(
          'GetLastError'),
    );
  }

  final _CreateFileWDart createFile;
  final _FlushFileBuffersDart flushFileBuffers;
  final _CloseHandleDart closeHandle;
  final _GetLastErrorDart getLastError;
}

/// 独占打开一个文件（不共享）：成功返回句柄，失败返回 -1。
int _holdFileNoShare(_Kernel32 k32, String path) {
  final ptr = path.toNativeUtf16();
  try {
    return k32.createFile(
        ptr, _genericRead, 0, nullptr, _openExisting, 0, 0);
  } finally {
    malloc.free(ptr);
  }
}

// ---------- loop / check：真实 updateStage 循环 + 杀后核查 ----------

RestoreJournal _killJournal(Directory dir, String taskId, RestoreStage stage) =>
    RestoreJournal(
      taskId: taskId,
      rollbackDir: p.join(dir.path, 'imports-rollback', 'kill'),
      stagingDir: p.join(dir.path, 'restore-staging', 'kill'),
      snapshotPath: p.join(dir.path, '.restore-snapshot-kill.db'),
      stage: stage,
      status: RestoreStatus.inProgress,
    );

Future<void> _runLoop(Directory dir) async {
  await dir.create(recursive: true);
  await File(p.join(dir.path, 'worker.pid')).writeAsString('$pid');
  final store = RestoreJournalStore(dataDir: dir);
  var current = _killJournal(dir, 'kill-0', RestoreStage.preparing);
  await store.writeInitial(current);
  await File(p.join(dir.path, 'ready.txt')).writeAsString('ready');
  const stages = [
    RestoreStage.preparing,
    RestoreStage.snapshotReady,
    RestoreStage.filesSwitching,
    RestoreStage.databaseRestoring,
  ];
  var v = 0;
  while (true) {
    v++;
    current = current.copyWith(
      taskId: 'kill-$v',
      stage: stages[v % stages.length],
    );
    try {
      await store.updateStage(current);
    } catch (e) {
      stderr.writeln('WORKER_ERROR v=$v $e');
      await stderr.flush();
      exit(3);
    }
    if (v % 10 == 0) {
      await File(p.join(dir.path, 'version.txt')).writeAsString('$v');
      stdout.writeln('VERSION=$v');
      await stdout.flush();
    }
    await Future.delayed(const Duration(milliseconds: 2));
  }
}

Future<int> _runCheck(Directory dir) async {
  final store = RestoreJournalStore(dataDir: dir);
  RestoreJournal? recovered;
  try {
    recovered = await store.locateAndRecover();
  } on JournalCorruptException catch (e) {
    record('[7/8] killtest: FAIL — 杀进程后恢复定位抛 JournalCorruptException：$e');
    return 1;
  }
  if (recovered == null) {
    record('[7/8] killtest: FAIL — 杀进程后三处均无日志文件（worker 可能没跑起来）');
    return 1;
  }
  // 正式日志已由 locateAndRecover 校验通过（checksum 含在 fromJson 里）；
  // 再实地确认 tmp 已清、备份（Windows 下应存在）若存在则为完整旧版。
  final tmpGone = !store.tmpFile.existsSync();
  var backupNote = '备份不存在';
  if (store.backupFile.existsSync()) {
    try {
      final bak = await store.validateFile(store.backupFile);
      backupNote = '备份存在且为完整旧版（taskId=${bak.taskId}）';
    } on JournalCorruptException {
      record('[7/8] killtest: FAIL — 杀进程后备份文件损坏');
      return 1;
    }
  }
  var maxVersion = '?';
  final versionFile = File(p.join(dir.path, 'version.txt'));
  if (versionFile.existsSync()) {
    maxVersion = versionFile.readAsStringSync().trim();
  }
  if (!tmpGone) {
    record('[7/8] killtest: FAIL — 恢复定位后临时日志仍残留');
    return 1;
  }
  record('[7/8] killtest: PASS — 杀进程后正式日志完整（taskId=${recovered.taskId}，'
      'stage=${recovered.stage.name}，checksum 校验通过，非旧即新、无半截）；'
      'worker 至少跑到 v$maxVersion（version.txt 每 10 版写一次）；tmp 已清；$backupNote');
  return 0;
}

// ---------- locktest：锁文件 + 真实 atomicReplaceFile，记录实际错误码 ----------

Future<int> _runLocktest(Directory dir) async {
  if (!Platform.isWindows) {
    record('  证据·[3/8] lock-injection: SKIP（仅 Windows 有 ReplaceFileW，本机是 ${Platform.operatingSystem}）');
    return 0;
  }
  await dir.create(recursive: true);
  final k32 = _Kernel32.load();
  var intact = true;

  Future<String> runCase(String label, String lockTarget) async {
    final formal = File(p.join(dir.path, 'restore-journal.json'));
    final tmp = File(p.join(dir.path, 'restore-journal.json.tmp'));
    final bak = File(p.join(dir.path, 'restore-journal.json.bak'));
    for (final f in [formal, tmp, bak]) {
      if (f.existsSync()) f.deleteSync();
    }
    await formal.writeAsString('{"formatVersion":1,"taskId":"lock-1"}',
        flush: true);
    await tmp.writeAsString('{"formatVersion":1,"taskId":"lock-2"}',
        flush: true);
    final handle = _holdFileNoShare(k32, lockTarget);
    if (handle == _invalidHandleValue) {
      return '$label：锁不住目标文件，跳过';
    }
    final code = await atomicReplaceFile(
      target: formal.path,
      replacement: tmp.path,
      backup: bak.path,
    );
    k32.closeHandle(handle);
    final formalOk = formal.readAsStringSync().contains('lock-1');
    final tmpOk = tmp.readAsStringSync().contains('lock-2');
    if (!formalOk || !tmpOk) intact = false;
    return '$label：ReplaceFileW 错误码=$code，正式日志${formalOk ? '仍完整' : '已损坏'}，'
        '临时日志${tmpOk ? '仍完整' : '已损坏'}';
  }

  final a = await runCase('A（锁正式日志，预期 1175）', p.join(dir.path, 'restore-journal.json'));
  final b = await runCase('B（锁临时日志，预期 1176）', p.join(dir.path, 'restore-journal.json.tmp'));
  // C：预置备份 + 锁临时日志（预期 1177）
  final formalC = File(p.join(dir.path, 'restore-journal.json'));
  final tmpC = File(p.join(dir.path, 'restore-journal.json.tmp'));
  final bakC = File(p.join(dir.path, 'restore-journal.json.bak'));
  for (final f in [formalC, tmpC, bakC]) {
    if (f.existsSync()) f.deleteSync();
  }
  await formalC.writeAsString('{"formatVersion":1,"taskId":"lock-1"}',
      flush: true);
  await tmpC.writeAsString('{"formatVersion":1,"taskId":"lock-2"}',
      flush: true);
  await bakC.writeAsString('{"formatVersion":1,"taskId":"lock-1"}',
      flush: true);
  final handleC = _holdFileNoShare(k32, tmpC.path);
  var c = 'C：锁不住临时日志，跳过';
  if (handleC != _invalidHandleValue) {
    final code = await atomicReplaceFile(
      target: formalC.path,
      replacement: tmpC.path,
      backup: bakC.path,
    );
    k32.closeHandle(handleC);
    final formalOk = formalC.readAsStringSync().contains('lock-1');
    if (!formalOk) intact = false;
    c = 'C（预置备份 + 锁临时日志，预期 1177）：ReplaceFileW 错误码=$code，'
        '正式日志${formalOk ? '仍完整' : '已损坏'}';
  }
  record('  证据·[3/8] lock-injection: $a；$b；$c。'
      '（1175/1176/1177 未逼出为预期内：上轮实测读到 0 和 32；'
      '三状态的磁盘布局分派由 flutter 测试 [3/8] 的注入 fake 覆盖，方案允许“注入或模拟”；'
      '三次注入后文件${intact ? '均完好' : '有损坏——见上行'}）');
  return intact ? 0 : 1;
}

// ---------- fsyncprobe：只读打开目录句柄的对照 ----------

int _runFsyncProbe(Directory dir) {
  if (!Platform.isWindows) {
    record('  证据·[4/8] fsyncprobe: SKIP（仅 Windows 有此 FFI 分支，本机是 ${Platform.operatingSystem}）');
    return 0;
  }
  dir.createSync(recursive: true);
  final k32 = _Kernel32.load();
  final ptr = dir.path.toNativeUtf16();
  try {
    final handle = k32.createFile(
      ptr,
      _genericRead,
      _fileShareRead | _fileShareWrite | _fileShareDelete,
      nullptr,
      _openExisting,
      _fileFlagBackupSemantics,
      0,
    );
    if (handle == _invalidHandleValue) {
      final code = k32.getLastError();
      record('  证据·[4/8] fsyncprobe（只读打开目录句柄）: 句柄打不开，错误码=$code'
          '（上轮同一做法报 5；真实代码改用 GENERIC_READ|GENERIC_WRITE，见 flutter 测试 [4/8]）');
      return 0;
    }
    try {
      final ok = k32.flushFileBuffers(handle);
      if (ok == 0) {
        final code = k32.getLastError();
        record('  证据·[4/8] fsyncprobe（只读打开目录句柄）: FlushFileBuffers 失败，错误码=$code'
            '（上轮同一做法报 5；真实代码改用 GENERIC_READ|GENERIC_WRITE，见 flutter 测试 [4/8]）');
      } else {
        record('  证据·[4/8] fsyncprobe（只读打开目录句柄）: 居然成功了（上轮报 5）——'
            '真实代码仍用 GENERIC_READ|GENERIC_WRITE，以 flutter 测试 [4/8] 的结果为准');
      }
      return 0;
    } finally {
      k32.closeHandle(handle);
    }
  } finally {
    malloc.free(ptr);
  }
}

void _usage() {
  stdout.writeln('用法：dart tool/win11_b2_verify_worker.dart <loop|check|locktest|fsyncprobe> <工作目录>');
}

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    _usage();
    exit(2);
  }
  final mode = args[0];
  final dir = Directory(args[1]);
  switch (mode) {
    case 'loop':
      await _runLoop(dir);
    case 'check':
      exit(await _runCheck(dir));
    case 'locktest':
      exit(await _runLocktest(dir));
    case 'fsyncprobe':
      exit(_runFsyncProbe(dir));
    default:
      _usage();
      exit(2);
  }
}
