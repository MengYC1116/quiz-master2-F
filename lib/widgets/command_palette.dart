// 十九批 A4：全局 Ctrl+K 命令面板（板子 §6.1）。
//
// 样式按板子：遮罩 rgba(15,23,42,.45)、面板最大宽 620px、圆角 14px、
// 输入框 17px、分组标题 12px #94A3B8、条目 14px（悬停/选中底
// #E1EDFF）、hint 计数右对齐 12px #94A3B8、列表区最大高 46vh、
// 底部快捷键栏「↑↓ 选择 / Enter 打开 / Esc 关闭 / 不搜题干文字」。
//
// 呼出：app.dart 的全局 HardwareKeyboard 监听（任意页面 Ctrl+K /
// Cmd+K）；不加页面右下角浮动按钮（板子注明是演示用）。
// 键盘：↑↓ 移动选中、Enter 应用、Esc/点遮罩关闭。方向键不能走
// TextField 上层的 CallbackShortcuts——文本框的默认快捷键会先
// 吞掉方向键（见 default_text_editing_shortcuts.dart），所以本
// 面板用 HardwareKeyboard.addHandler 在焦点派发之前拦截。
// 计数：各条目的 hint 取真实后端数据（见 _load 里
// countQuestionsForConditions，与点进去看到的结果数同一口径）。
// 选中后关面板、调 onApply（conditions + 显示名）；由调用方决定
// 是直接应用（错题本页内）还是先切到 /wrongbook 再应用（app 层）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/repository.dart';
import '../data/review_scheduler.dart';
import '../models/models.dart';
import '../state/wrongbook_notifier.dart';
import '../theme/design_tokens.dart';

/// 命令面板是否正打开（app 层 Ctrl+K 监听用：面板已开时不再叠开一层）。
class CommandPalette extends StatefulWidget {
  const CommandPalette({
    super.key,
    required this.repo,
    required this.onApply,
    this.scheduler,
  });

  /// 面板打开时为 true（State 的 initState/dispose 维护）。
  static bool isOpen = false;

  /// 测试用：清除异常中断留下的打开状态标记。
  @visibleForTesting
  static void resetForTest() {
    isOpen = false;
  }

  final QuestionRepository repo;

  /// 选中一条后的回调（条件 + 显示名，如「洛必达法则」/「概念不清 · 未解决」）。
  final void Function(Map<String, dynamic> conditions, String label) onApply;

  /// FSRS 全量迁移包 4：hint 计数要 FSRS 数据（复习状态筛选的
  /// 条目与点进去看到的结果数同一口径）；不传时按无 FSRS 数据计。
  final ReviewScheduler? scheduler;

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _PaletteGroup {
  const _PaletteGroup({required this.title, required this.items});
  final String title;
  final List<_PaletteItem> items;
}

class _PaletteItem {
  const _PaletteItem({
    required this.icon,
    required this.name,
    required this.conditions,
    required this.hint,
  });

  /// 板子里的分组符号：★ / 📁 / ✕ / ◆ / ＃ / ▤（文字符号）。
  final String icon;

  /// 显示名（不含符号，如「洛必达法则」「概念不清 · 未解决」）。
  final String name;

  /// 点按后应用的查找条件（与 SavedSearch.conditions 同一形状）。
  final Map<String, dynamic> conditions;

  /// 右侧 hint，如「31 道」「数学 · 23 道」「试卷 · 26 道」。
  final String hint;

  String get label => '$icon $name';

  /// 过滤用：只按名字匹配（不含符号）。
  bool matches(String query) =>
      query.isEmpty || name.toLowerCase().contains(query.toLowerCase());
}

class _CommandPaletteState extends State<CommandPalette> {
  final _queryCtrl = TextEditingController();
  final Map<int, GlobalKey> _itemKeys = <int, GlobalKey>{};
  bool _loading = true;
  List<_PaletteGroup> _groups = const [];
  String _query = '';
  int _selected = 0;

  /// 当前可见（按输入过滤后）的条目，按分组顺序展平。
  List<_PaletteItem> get _visible {
    final out = <_PaletteItem>[];
    for (final g in _groups) {
      for (final item in g.items) {
        if (item.matches(_query)) out.add(item);
      }
    }
    return out;
  }

  /// 当前可见的分组（过滤后空分组不画标题）。
  List<_PaletteGroup> get _visibleGroups {
    final out = <_PaletteGroup>[];
    for (final g in _groups) {
      final items = g.items.where((i) => i.matches(_query)).toList();
      if (items.isNotEmpty) out.add(_PaletteGroup(title: g.title, items: items));
    }
    return out;
  }

  @override
  void initState() {
    super.initState();
    CommandPalette.isOpen = true;
    HardwareKeyboard.instance.addHandler(_handleKey);
    unawaited(_load());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    CommandPalette.isOpen = false;
    _queryCtrl.dispose();
    super.dispose();
  }

  /// 焦点派发之前拦截：↑↓ 移动选中、Enter 应用、Esc 关闭。
  /// 可打印字符返回 false，放行给输入框。
  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // P2-G6：中文输入法正在组合输入时放行，不拦截选词/上屏回车或 Esc。
    if (_queryCtrl.value.composing.isValid) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      final n = _visible.length;
      if (n > 0) {
        final next = (_selected + 1).clamp(0, n - 1);
        setState(() {
          _selected = next;
        });
        _scrollSelectedIntoView(next);
      }
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      final n = _visible.length;
      if (n > 0) {
        final next = (_selected - 1).clamp(0, n - 1);
        setState(() {
          _selected = next;
        });
        _scrollSelectedIntoView(next);
      }
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _applySelected();
      return true;
    }
    return false;
  }

  void _scrollSelectedIntoView(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final itemContext = _itemKeys[index]?.currentContext;
      if (itemContext == null) return;
      Scrollable.ensureVisible(
        itemContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 90),
      );
    });
  }

  Future<void> _load() async {
    List<_PaletteGroup> groups = const [];
    try {
      final repo = widget.repo;
      final results = await Future.wait([
        repo.subjects(),
        repo.all(includeArchived: true),
        repo.folders(),
        repo.exams(),
        repo.tags(),
        repo.knowledgePoints(),
        repo.savedSearches(),
        repo.fsrsPoolQuestionIds(),
      ]);
      final subjects = results[0] as List<Subject>;
      final questions = results[1] as List<Question>;
      final folders = results[2] as List<Folder>;
      final exams = results[3] as List<Exam>;
      final tags = results[4] as List<String>;
      final kps = results[5] as List<KnowledgePoint>;
      final saved = results[6] as List<SavedSearch>;
      final poolIds = results[7] as Set<String>;

      final subjectNames = {for (final s in subjects) s.id: s.name};
      String subjectName(String id) => subjectNames[id] ?? '';

      // P1-J3：单遍 O(Q) 扫描算出所有文件夹/错因/知识点/标签/试卷计数，
      // 避免为每个条目全量跑一次 filteredAll()；仅「我的查找」带复合条件时走通用计数。
      final folderChildren = <String, List<String>>{};
      for (final f in folders) {
        final pid = f.parentId;
        if (pid != null) {
          (folderChildren[pid] ??= []).add(f.id);
        }
      }
      final folderDescendantCache = <String, Set<String>>{};
      Set<String> descendantsOf(String folderId) {
        return folderDescendantCache.putIfAbsent(folderId, () {
          final result = <String>{folderId};
          final stack = <String>[folderId];
          while (stack.isNotEmpty) {
            final cur = stack.removeLast();
            for (final child in folderChildren[cur] ?? const <String>[]) {
              if (result.add(child)) stack.add(child);
            }
          }
          return result;
        });
      }

      final folderSubtreeById = {
        for (final f in folders) f.id: descendantsOf(f.id),
      };
      final folderCounts = <String, int>{};
      final causeCounts = <String, int>{};
      final kpCounts = <String, int>{};
      final tagCounts = <String, int>{};
      final examCounts = <String, int>{};
      final causes = <String>{...ErrorTypes.fixed};

      // 与 WrongbookState.filteredAll() 在 list 视图下同口径：isOrganized && !isArchived。
      for (final q in questions) {
        if (!q.isOrganized || q.isArchived) continue;
        for (final c in q.allCauses) {
          causes.add(c);
          causeCounts[c] = (causeCounts[c] ?? 0) + 1;
        }
        for (final kpId in q.knowledgePointIds) {
          kpCounts[kpId] = (kpCounts[kpId] ?? 0) + 1;
        }
        for (final t in q.tags) {
          tagCounts[t] = (tagCounts[t] ?? 0) + 1;
        }
        final eid = q.examId;
        if (eid != null) {
          examCounts[eid] = (examCounts[eid] ?? 0) + 1;
        }
        if (q.folderIds.isNotEmpty) {
          for (final f in folders) {
            if (f.subjectId != q.subjectId) continue;
            final sub = folderSubtreeById[f.id]!;
            if (q.folderIds.any(sub.contains)) {
              folderCounts[f.id] = (folderCounts[f.id] ?? 0) + 1;
            }
          }
        }
      }

      var nextDueByQ = const <String, DateTime>{};
      if (saved.isNotEmpty && widget.scheduler != null) {
        try {
          nextDueByQ = await repo.fsrsNextDueByQuestion(
            scheduler: widget.scheduler!,
          );
        } catch (_) {
          // 读不到按空表。
        }
      }
      int countSaved(Map<String, dynamic> conditions) =>
          countQuestionsForConditions(
            questions: questions,
            subjects: subjects,
            folders: folders,
            exams: exams,
            kps: kps,
            recordsByQ: const {},
            conditions: conditions,
            fsrsPoolIds: poolIds,
            fsrsNextDueByQuestion: nextDueByQ,
          );
      final built = <_PaletteGroup>[];
      if (saved.isNotEmpty) {
        built.add(
          _PaletteGroup(
            title: '我的查找',
            items: [
              for (final s in saved)
                _PaletteItem(
                  icon: '★',
                  name: s.name,
                  conditions: s.conditions,
                  hint: '${countSaved(s.conditions)} 道',
                ),
            ],
          ),
        );
      }
      if (folders.isNotEmpty) {
        built.add(
          _PaletteGroup(
            title: '文件夹',
            items: [
              for (final f in folders)
                _PaletteItem(
                  icon: '📁',
                  name: f.name,
                  conditions: {'folderId': f.id, 'subjectId': f.subjectId},
                  hint:
                      '${subjectName(f.subjectId)} · ${folderCounts[f.id] ?? 0} 道',
                ),
            ],
          ),
        );
      }
      if (causes.isNotEmpty) {
        built.add(
          _PaletteGroup(
            title: '错因',
            items: [
              for (final c in causes)
                _PaletteItem(
                  icon: '✕',
                  name: c,
                  conditions: {'cause': c},
                  hint: '${causeCounts[c] ?? 0} 道',
                ),
            ],
          ),
        );
      }
      if (kps.isNotEmpty) {
        built.add(
          _PaletteGroup(
            title: '知识点',
            items: [
              for (final kp in kps)
                _PaletteItem(
                  icon: '◆',
                  name: kp.name,
                  conditions: {
                    'kpIds': [kp.id],
                  },
                  hint:
                      '${subjectName(kp.subjectId)} · ${kpCounts[kp.id] ?? 0} 道',
                ),
            ],
          ),
        );
      }
      if (tags.isNotEmpty) {
        built.add(
          _PaletteGroup(
            title: '标签',
            items: [
              for (final t in tags)
                _PaletteItem(
                  icon: '＃',
                  name: t,
                  conditions: {
                    'tags': [t],
                  },
                  hint: '${tagCounts[t] ?? 0} 道',
                ),
            ],
          ),
        );
      }
      if (exams.isNotEmpty) {
        built.add(
          _PaletteGroup(
            title: '试卷',
            items: [
              for (final e in exams)
                _PaletteItem(
                  icon: '▤',
                  name: e.name,
                  conditions: {'examId': e.id},
                  hint: '试卷 · ${examCounts[e.id] ?? 0} 道',
                ),
            ],
          ),
        );
      }
      groups = built;
    } catch (_) {
      // 读库失败时面板只显示空态，不抛到调用方。
      groups = const [];
    }
    if (!mounted) return;
    setState(() {
      _groups = groups;
      _loading = false;
      _selected = 0;
    });
  }

  void _applySelected() {
    final visible = _visible;
    if (visible.isEmpty) return;
    final item = visible[_selected.clamp(0, visible.length - 1)];
    _apply(item);
  }

  void _apply(_PaletteItem item) {
    Navigator.of(context).pop();
    widget.onApply(item.conditions, item.name);
  }

  @override
  Widget build(BuildContext context) {
    final palette = DesignTokens.of(Theme.of(context).brightness);
    final hintGrey = palette.muted;
    final line = palette.line;
    final selectedBg = palette.accentSoft;
    final height = MediaQuery.of(context).size.height;
    final visible = _visible;
    final selected = _selected.clamp(0, visible.isEmpty ? 0 : visible.length - 1);
    var flatIndex = -1;
    return Dialog(
      key: const Key('command-palette'),
      alignment: Alignment.topCenter,
      backgroundColor: palette.surface,
      insetPadding: EdgeInsets.only(
        top: height * 0.09,
        left: 24,
        right: 24,
        bottom: 24,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
      ),
      child: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
              child: TextField(
                key: const Key('command-palette-input'),
                controller: _queryCtrl,
                autofocus: true,
                style: TextStyle(fontSize: 17, color: palette.ink),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: '搜我的查找、文件夹、错因、知识点、标签、试卷…',
                  hintStyle: TextStyle(color: hintGrey),
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onChanged: (v) {
                  setState(() {
                    _query = v.trim();
                    _selected = 0;
                  });
                },
                onSubmitted: (_) => _applySelected(),
              ),
            ),
            Divider(height: 1, color: line),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: height * 0.46),
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : visible.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(
                        '没有匹配的查找，换个词试试',
                        style: TextStyle(fontSize: 13.5, color: hintGrey),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.all(8),
                      shrinkWrap: true,
                      children: [
                        for (final g in _visibleGroups) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                            child: Text(
                              g.title,
                              style: TextStyle(
                                fontSize: 12,
                                color: hintGrey,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          for (final item in g.items)
                            Builder(
                              builder: (context) {
                                flatIndex++;
                                final idx = flatIndex;
                                final isSelected = idx == selected;
                                return MouseRegion(
                                  key: _itemKeys.putIfAbsent(idx, GlobalKey.new),
                                  onEnter: (_) {
                                    if (_selected != idx) {
                                      setState(() => _selected = idx);
                                    }
                                  },
                                  child: InkWell(
                                    onTap: () => _apply(item),
                                    borderRadius: BorderRadius.circular(8),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 9,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isSelected
                                            ? selectedBg
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Row(
                                        children: [
                                          Text(
                                            item.label,
                                            style: TextStyle(
                                              fontSize: 14,
                                              color: palette.ink,
                                            ),
                                          ),
                                          const Spacer(),
                                          Text(
                                            item.hint,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: hintGrey,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      ],
                    ),
            ),
            Divider(height: 1, color: line),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  Text('↑↓ 选择', style: TextStyle(fontSize: 12, color: hintGrey)),
                  const SizedBox(width: 14),
                  Text('Enter 打开', style: TextStyle(fontSize: 12, color: hintGrey)),
                  const SizedBox(width: 14),
                  Text('Esc 关闭', style: TextStyle(fontSize: 12, color: hintGrey)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
