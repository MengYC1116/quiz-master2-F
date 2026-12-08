// ARCH-PLAN-A 第 2 阶段（B 路）：错题本页的状态层。
//
// 状态是 [WrongbookState]（书架 / 目录 / 列表三个子页共用；
// 唯一真源仍是 SQLite；本 Provider 只做“响应式读取 + 写回”，
// 不另存一份）。读：`ref.watch(wrongbookProvider)`；
// 写：`ref.read(wrongbookProvider.notifier).openDirectory(...)` 等。
//
// 页面本地 State（不进 Provider）：四个输入框的控制器
// （搜索 / 目录搜索 / 新文件夹 / 改名）与弹窗、SnackBar、
// 路由回调（`onOpenDetail` / `onGoReview` / `onGoCollect` /
// `onGoOrganize` / `onGoSubjects` / `onOpenHome`）——
// 见 `wrongbook_page.dart`。分页与筛选状态按方案 §四第 2 阶段
// 收进 Provider（与 D-34 注意 ① 的一般划分不同，本页以方案
// 第 2 阶段的明确要求为准）。
//
// 约定：
// - 纯界面字段改动走 [WrongbookNotifier.update]（`copyWith` 描述
//   新状态）；业务动作（读库、写库、多步编排）走具名方法。
// - 写库方法返回要弹的提示文案（`String?`，null 表示静默成功）；
//   批量加入复习返回 `({String message, bool showReviewAction})`，
//   页面据此决定 SnackBar 是否带“开始复习”入口。
//   方法只返回结果，不碰 BuildContext、不弹 Dialog、不调导航。
// - 角标走 `badgeCountsProvider`（第 4 阶段：订阅 `DataChangeBus`，
//   见 `badge_counts_provider.dart`）。
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/data_change_events.dart';
import '../data/p3_review_entries.dart';
import '../data/repository.dart';
import '../models/models.dart';
import '../services/pdf_export/export_route.dart';
import 'detail_notifier.dart';
import 'repository_provider.dart';
import 'review_notifier.dart';
import 'subject_sort.dart';

/// 错题本页的状态 Provider（ARCH-PLAN-A 第 2 阶段）。
/// 书架 / 目录 / 列表三个子页共用一个 Provider。
///
/// D-49：声明 `dependencies`（与 detailProvider 同一缺陷：不声明时
/// Riverpod 3.x 把 Provider 挂到根容器，`build()` 里读到的
/// `wrongbookInitialProvider` 是默认值而非页面嵌套 Scope 的 override）。
final wrongbookProvider =
    NotifierProvider.autoDispose<WrongbookNotifier, WrongbookState>(
      WrongbookNotifier.new,
      dependencies: [
        wrongbookInitialProvider,
        repositoryProvider,
        reviewSchedulerProvider,
      ],
    );

/// 错题本页的构造参数（初始落点，二十三批 D-250 恢复 2026-11-16
/// 条件落点）：带错因 / 知识点 / 文件夹筛选进来 → 列表页
///（学科只定列表的范围）；只带学科进来 → 目录页；
/// 都不带 → 书架。
/// 页面外壳经 `ProviderScope` 注入；Notifier 的 `build()` 里读它，
/// 不在 `initState` 里改 Provider（Riverpod 禁止在 build /
/// initState 等生命周期里同步改 Provider）。
class WrongbookInitial {
  const WrongbookInitial({
    this.subjectId,
    this.filterCause,
    this.filterKnowledgePointId,
    this.filterFolderId,
  });

  final String? subjectId;
  final String? filterCause;
  final String? filterKnowledgePointId;

  /// 十九批 A：详情页右栏「打开列表 ›」跳进来时按该文件夹筛选
  ///（与 filterCause / filterKnowledgePointId 同款深链路参数，
  /// 见 build() 的初始落点）。
  final String? filterFolderId;

  // D-50：外壳每次 build 都新建一个实例；补 `==` / `hashCode` 使
  // 值相等的实例比较相等（同款见 `DetailInitial` / `ReviewInitial`）。
  // 注意：实测证实 Riverpod 3.5.0 里 `dependencies` 只决定挂载容器，
  // `ref.read` 不订阅——挂载后 override 再变，已挂载的 notifier
  // 不重建、initial 只在挂载时读一次（D-50 回归测试锁定此语义）。
  @override
  bool operator ==(Object other) =>
      other is WrongbookInitial &&
      other.subjectId == subjectId &&
      other.filterCause == filterCause &&
      other.filterKnowledgePointId == filterKnowledgePointId &&
      other.filterFolderId == filterFolderId;

  @override
  int get hashCode =>
      Object.hash(subjectId, filterCause, filterKnowledgePointId, filterFolderId);
}

/// 初始落点 Provider：默认空（书架）；页面外壳按构造参数 override。
final wrongbookInitialProvider = Provider<WrongbookInitial>(
  (ref) => const WrongbookInitial(),
);

/// 错题本的视图（同一路由 /wrongbook 内的四层）。
enum WrongbookView { shelf, directory, list, archived }

/// 拖拽落点（目录页）：拖到行上 = 移进去；拖到「全部题目」上 = 移回顶层。
enum FolderDropKind { into, promote }

/// `copyWith` 里“显式置 null”与“不改”的区分标记。
const _unset = Object();

/// 错题本页的全部业务数据 + 分页 / 筛选 / 选择等会话状态。
class WrongbookState {
  const WrongbookState({
    this.loading = true,
    this.loadError = false,
    this.errorDismissed = false,
    this.hasLoaded = false,
    this.subjects = const [],
    this.questions = const [],
    this.folders = const [],
    this.exams = const [],
    this.allTags = const [],
    this.kps = const [],
    this.dueCounts = const {},
    this.pendingOrganizeCounts = const {},
    this.recordsByQ = const {},
    this.view = WrongbookView.shelf,
    this.subjectId,
    this.folderId,
    this.shelfPage = 0,
    this.expandedFolders = const {},
    this.folderSearch = '',
    this.selectingMove = false,
    this.moveSelection = const {},
    this.moveTargetId = '__top__',
    this.renamingId,
    this.draggingId,
    this.dragOverKey,
    this.search = '',
    this.filterExamId,
    this.filterErrorType,
    // 十四批 M1：题型筛选。null = 全部；'' = 只看待确认；其余 = 该题型值。
    this.filterQuestionType,
    this.filterTimeRange = 'all',
    this.filterReviewStatus = 'all',
    this.filterCauseName,
    this.filterFavorite = false,
    this.filterOverdue = false,
    this.filterTags = const {},
    this.filterKpIds = const {},
    this.filterOpen = false,
    this.sort = 'new',
    this.pageSize = 10,
    this.page = 0,
    this.viewMode = 'large',
    this.viewModeInitialized = false,
    this.sortInitialized = false,
    this.pageSizeInitialized = false,
    this.hoverBookId,
    this.batchMode = false,
    this.selected = const {},
    // 十六批 B（D-190）：导出勾选集合，与批量操作的 selected 分开。
    this.exportSelected = const {},
    // P3 入口 1（D6）：加入复习的独立选择状态，与导出（exportSelected）
    // 与通用批量（selected）三套互斥——进导出/批量模式时另两套清空
    //（见 wrongbook_page.dart 的 _toggleBatchMode / _enterExportMode）。
    this.reviewSelected = const {},
    this.reviewSelectAllFiltered = false,
    this.reviewFilterKey,
    // P3 入口 1：已在 FSRS 复习池里的题 id（load() 时读库；未知时为空集）。
    this.fsrsPoolIds = const {},
    // FSRS 全量迁移包 4：池里已开始正式复习的题 → 下次到期时间
    //（调度器 nextDueAt 同口径：未开始的卡无下次到期日，不进 map；
    // 未加入复习的题也不进 map）。pill / 筛选 / 排序共用这份数据。
    this.fsrsNextDueByQuestion = const {},
    this.batchFolderId,
    this.inBookArchived = false,
    // 十九批 A3：存下来的查找（saved_searches 表）与本会话的最近搜过
    //（只放内存，不入库；最近 4 条）。
    this.savedSearches = const [],
    this.recentSearches = const [],
    this.subjectMap = const {},
    this.folderMap = const {},
    this.examMap = const {},
    this.kpMap = const {},
    this.searchHaystackById = const {},
  });

  final bool loading;

  /// _load() 读库失败态（SR-P2-48）：失败不一直转圈，出错误横幅 + 重试。
  final bool loadError;
  final bool errorDismissed;
  final bool hasLoaded;

  // B8-1：空表是删光学科后的合法状态，不再回退预设三科。
  final List<Subject> subjects;
  final List<Question> questions;
  final List<Folder> folders;
  final List<Exam> exams;
  final List<String> allTags;
  final List<KnowledgePoint> kps;
  /// 封面每科到期数（`fsrsDueCountsBySubject`；2026-11-25 口径迁移
  /// §2.1/§4：与首页学科行、左导航复习角标同一口径；旧
  /// `subjectCounts()` 三数（要复习/待复查/已解决）已不再用于封面）。
  final Map<String, int> dueCounts;

  /// 封面每科待整理数（`pendingOrganizeBySubject`；与首页学科行
  /// 同一口径；2026-11-25 口径迁移 §2.1）。
  final Map<String, int> pendingOrganizeCounts;

  final Map<String, List<CauseRecord>> recordsByQ;

  /// P1-J5：预建索引表与搜索缓存（load 时算出，避免 filteredAll/searchHaystack O(Q*F) 扫表）。
  final Map<String, Subject> subjectMap;
  final Map<String, Folder> folderMap;
  final Map<String, Exam> examMap;
  final Map<String, KnowledgePoint> kpMap;
  final Map<String, String> searchHaystackById;

  final WrongbookView view;
  final String? subjectId;
  final String? folderId;
  final int shelfPage;

  // 目录页
  final Set<String> expandedFolders;
  final String folderSearch;
  final bool selectingMove;
  final Set<String> moveSelection;
  final String moveTargetId;
  final String? renamingId;
  final String? draggingId;
  final String? dragOverKey;

  // 列表页
  final String search;
  final String? filterExamId;
  final String? filterErrorType;

  /// 十四批 M1：题型筛选。null = 全部；'' = 只看待确认；其余 = 该题型值。
  final String? filterQuestionType;
  final String filterTimeRange; // all / week / month
  /// FSRS 全量迁移包 4：复习状态筛选（all / due 已到期 /
  /// notDue 未到期 / notStarted 未开始 / notJoined 未加入复习）。
  final String filterReviewStatus;
  final String? filterCauseName;
  final bool filterFavorite;
  final bool filterOverdue;
  final Set<String> filterTags;
  final Set<String> filterKpIds;
  final bool filterOpen;
  final String
  sort; // new / old / subj-asc / subj-desc / due-asc / due-desc
  final int pageSize;
  final int page;
  final String viewMode; // large / compact
  final bool viewModeInitialized;
  final bool sortInitialized;
  final bool pageSizeInitialized;

  /// 书架悬停的书（HTML `.nb-book:hover`：上移 4px、阴影加深）。
  final String? hoverBookId;
  final bool batchMode;
  final Set<String> selected;

  /// 十六批 B（D-190）：导出勾选的题目 ID（按 ID 持有，与当前页 /
  /// 筛选无关）。翻页、换筛选、切视图都不丢，只在题目从库里消失时
  /// 由 load() 收敛；导出成功后由页面清空。与批量操作的 [selected]
  /// 分开——批量删除 / 移文件夹等不得动它。
  final Set<String> exportSelected;

  /// P3 入口 1：加入复习的勾选（独立于 [selected] 与 [exportSelected]）。
  final Set<String> reviewSelected;

  /// P3 入口 1：全选口径——true = “全选（仅复习）”（选择范围是
  /// 当前筛选的全部题，不限当前页；点确认时按当时筛选重算，不用
  /// [reviewSelected] 里的快照）；false = 只勾选 [reviewSelected]
  /// 里的题（“勾选当前页（仅复习）”把当页 id 加进来）。
  final bool reviewSelectAllFiltered;

  /// P3 入口 1：点“全选（仅复习）”时的筛选条件键（见
  /// [conditionsKey]）。筛选变了（键对不上）就清空旧选择，不隐式
  /// 扩大范围。
  final String? reviewFilterKey;

  /// P3 入口 1：已在 FSRS 复习池里的题 id（行内标“已在复习”用）。
  final Set<String> fsrsPoolIds;

  /// FSRS 全量迁移包 4：池里已开始正式复习的题 → 下次到期时间
  ///（调度器 nextDueAt 同口径：未开始的卡无下次到期日，不进 map；
  /// 未加入复习的题也不进 map）。pill / 筛选 / 排序共用这份数据。
  final Map<String, DateTime> fsrsNextDueByQuestion;

  final String? batchFolderId;
  final bool inBookArchived;

  /// 十九批 A3：存下来的查找（库里 saved_searches 表，最新存的在前）。
  final List<SavedSearch> savedSearches;

  /// 十九批 A3：本会话最近搜过（只放内存，不入库；最新在前，最多 4 条）。
  /// 一条 = 显示名 + 条件（与 SavedSearch 同一形状，id 为 'recent:$label'）。
  final List<SavedSearch> recentSearches;

  WrongbookState copyWith({
    bool? loading,
    bool? loadError,
    bool? errorDismissed,
    bool? hasLoaded,
    List<Subject>? subjects,
    List<Question>? questions,
    List<Folder>? folders,
    List<Exam>? exams,
    List<String>? allTags,
    List<KnowledgePoint>? kps,
    Map<String, int>? dueCounts,
    Map<String, int>? pendingOrganizeCounts,
    Map<String, List<CauseRecord>>? recordsByQ,
    WrongbookView? view,
    Object? subjectId = _unset,
    Object? folderId = _unset,
    int? shelfPage,
    Set<String>? expandedFolders,
    String? folderSearch,
    bool? selectingMove,
    Set<String>? moveSelection,
    String? moveTargetId,
    Object? renamingId = _unset,
    Object? draggingId = _unset,
    Object? dragOverKey = _unset,
    String? search,
    Object? filterExamId = _unset,
    Object? filterErrorType = _unset,
    Object? filterQuestionType = _unset,
    String? filterTimeRange,
    String? filterReviewStatus,
    Object? filterCauseName = _unset,
    bool? filterFavorite,
    bool? filterOverdue,
    Set<String>? filterTags,
    Set<String>? filterKpIds,
    bool? filterOpen,
    String? sort,
    int? pageSize,
    int? page,
    String? viewMode,
    bool? viewModeInitialized,
    bool? sortInitialized,
    bool? pageSizeInitialized,
    Object? hoverBookId = _unset,
    bool? batchMode,
    Set<String>? selected,
    Set<String>? exportSelected,
    Set<String>? reviewSelected,
    bool? reviewSelectAllFiltered,
    Object? reviewFilterKey = _unset,
    Set<String>? fsrsPoolIds,
    Map<String, DateTime>? fsrsNextDueByQuestion,
    Object? batchFolderId = _unset,
    bool? inBookArchived,
    List<SavedSearch>? savedSearches,
    List<SavedSearch>? recentSearches,
    Map<String, Subject>? subjectMap,
    Map<String, Folder>? folderMap,
    Map<String, Exam>? examMap,
    Map<String, KnowledgePoint>? kpMap,
    Map<String, String>? searchHaystackById,
  }) {
    return WrongbookState(
      loading: loading ?? this.loading,
      loadError: loadError ?? this.loadError,
      errorDismissed: errorDismissed ?? this.errorDismissed,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      subjects: subjects ?? this.subjects,
      questions: questions ?? this.questions,
      folders: folders ?? this.folders,
      exams: exams ?? this.exams,
      allTags: allTags ?? this.allTags,
      kps: kps ?? this.kps,
      dueCounts: dueCounts ?? this.dueCounts,
      pendingOrganizeCounts:
          pendingOrganizeCounts ?? this.pendingOrganizeCounts,
      recordsByQ: recordsByQ ?? this.recordsByQ,
      view: view ?? this.view,
      subjectId: subjectId == _unset ? this.subjectId : subjectId as String?,
      folderId: folderId == _unset ? this.folderId : folderId as String?,
      shelfPage: shelfPage ?? this.shelfPage,
      expandedFolders: expandedFolders ?? this.expandedFolders,
      folderSearch: folderSearch ?? this.folderSearch,
      selectingMove: selectingMove ?? this.selectingMove,
      moveSelection: moveSelection ?? this.moveSelection,
      moveTargetId: moveTargetId ?? this.moveTargetId,
      renamingId: renamingId == _unset
          ? this.renamingId
          : renamingId as String?,
      draggingId: draggingId == _unset
          ? this.draggingId
          : draggingId as String?,
      dragOverKey: dragOverKey == _unset
          ? this.dragOverKey
          : dragOverKey as String?,
      search: search ?? this.search,
      filterExamId: filterExamId == _unset
          ? this.filterExamId
          : filterExamId as String?,
      filterErrorType: filterErrorType == _unset
          ? this.filterErrorType
          : filterErrorType as String?,
      filterQuestionType: filterQuestionType == _unset
          ? this.filterQuestionType
          : filterQuestionType as String?,
      filterTimeRange: filterTimeRange ?? this.filterTimeRange,
      filterReviewStatus: filterReviewStatus ?? this.filterReviewStatus,
      filterCauseName: filterCauseName == _unset
          ? this.filterCauseName
          : filterCauseName as String?,
      filterFavorite: filterFavorite ?? this.filterFavorite,
      filterOverdue: filterOverdue ?? this.filterOverdue,
      filterTags: filterTags ?? this.filterTags,
      filterKpIds: filterKpIds ?? this.filterKpIds,
      filterOpen: filterOpen ?? this.filterOpen,
      sort: sort ?? this.sort,
      pageSize: pageSize ?? this.pageSize,
      page: page ?? this.page,
      viewMode: viewMode ?? this.viewMode,
      viewModeInitialized: viewModeInitialized ?? this.viewModeInitialized,
      sortInitialized: sortInitialized ?? this.sortInitialized,
      pageSizeInitialized: pageSizeInitialized ?? this.pageSizeInitialized,
      hoverBookId: hoverBookId == _unset
          ? this.hoverBookId
          : hoverBookId as String?,
      batchMode: batchMode ?? this.batchMode,
      selected: selected ?? this.selected,
      exportSelected: exportSelected ?? this.exportSelected,
      reviewSelected: reviewSelected ?? this.reviewSelected,
      reviewSelectAllFiltered:
          reviewSelectAllFiltered ?? this.reviewSelectAllFiltered,
      reviewFilterKey: reviewFilterKey == _unset
          ? this.reviewFilterKey
          : reviewFilterKey as String?,
      fsrsPoolIds: fsrsPoolIds ?? this.fsrsPoolIds,
      fsrsNextDueByQuestion:
          fsrsNextDueByQuestion ?? this.fsrsNextDueByQuestion,
      batchFolderId: batchFolderId == _unset
          ? this.batchFolderId
          : batchFolderId as String?,
      inBookArchived: inBookArchived ?? this.inBookArchived,
      savedSearches: savedSearches ?? this.savedSearches,
      recentSearches: recentSearches ?? this.recentSearches,
      subjectMap: subjectMap ?? this.subjectMap,
      folderMap: folderMap ?? this.folderMap,
      examMap: examMap ?? this.examMap,
      kpMap: kpMap ?? this.kpMap,
      searchHaystackById: searchHaystackById ?? this.searchHaystackById,
    );
  }

  // ---------- 派生数据（纯函数，原页面同名方法原样迁移） ----------

  /// 库里找学科：新学科用库里的名与色；找不到才回退 Subject.byId
  ///（数学兜底，只发生在数据不一致时）。
  Subject subjectOf(String id) =>
      subjectMap[id] ??
      subjects.firstWhere((s) => s.id == id, orElse: () => Subject.byId(id));

  List<Folder> subjectFolders(String subjectId) =>
      folders.where((f) => f.subjectId == subjectId).toList();

  List<Folder> topFolders(String subjectId) =>
      subjectFolders(subjectId).where((f) => f.parentId == null).toList()
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  List<Folder> subFolders(String parentId) =>
      folders.where((f) => f.parentId == parentId).toList()
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  /// 文件夹子树 id（含自己与子文件夹）。
  Set<String> subtreeIds(String folderId) {
    final ids = {folderId};
    for (final sub in subFolders(folderId)) {
      ids.addAll(subtreeIds(sub.id));
    }
    return ids;
  }

  /// 目录文件夹行计数：与题目列表默认视图同一收录口径（SR-P2-38
  /// 决定 (a)）：只收已整理、未归档的题。FSRS 全量迁移包 4：
  /// 默认隐藏规则取消后，已解决的题也不再排除，与列表一致。
  int folderCount(String folderId) {
    final ids = subtreeIds(folderId);
    return questions
        .where(
          (q) =>
              q.isOrganized &&
              !q.isArchived &&
              q.folderIds.any((id) => ids.contains(id)),
        )
        .length;
  }

  /// 删文件夹时会跟着删的题数：全部文件夹都在该子树里的题。
  int folderDeleteCount(String folderId) {
    final ids = subtreeIds(folderId);
    return questions
        .where(
          (q) =>
              q.folderIds.isNotEmpty &&
              q.folderIds.every((id) => ids.contains(id)),
        )
        .length;
  }

  /// 删文件夹时只解除关联的题数：在该子树里、同时也在别的题夹里的题。
  int folderDeleteMultiCount(String folderId) {
    final ids = subtreeIds(folderId);
    return questions
        .where(
          (q) =>
              q.folderIds.any((id) => ids.contains(id)) &&
              q.folderIds.any((id) => !ids.contains(id)),
        )
        .length;
  }

  /// 一题的 FSRS 复习状态（详情页同口径，见 [DetailReviewStatus]）：
  /// pill 只用 [DetailReviewStatus.inPool] 与
  /// [DetailReviewStatus.nextDueAt]（正式复习对错次数不进错题本
  /// pill，这里填 0）。
  DetailReviewStatus fsrsReviewStatusOf(Question q) =>
      DetailReviewStatus(
        inPool: fsrsPoolIds.contains(q.id),
        nextDueAt: fsrsNextDueByQuestion[q.id],
        formalCorrect: 0,
        formalWrong: 0,
      );

  /// 一题的 FSRS 状态键（筛选 / 排序用）：due 已到期 / notDue 未到期 /
  /// notStarted 未开始 / notJoined 未加入复习；与
  /// [reviewStatusPillLabel] 同口径（未加入复习 → 未开始 →
  /// 已到期 / 未到期按 nextDueAt 与 now 比）。
  String fsrsStatusKeyOf(Question q, {DateTime? now}) {
    final due = fsrsNextDueByQuestion[q.id];
    if (due == null) {
      return fsrsPoolIds.contains(q.id) ? 'notStarted' : 'notJoined';
    }
    return due.isAfter(now ?? DateTime.now()) ? 'notDue' : 'due';
  }

  /// 一题的下次到期时间（已开始正式复习的卡才有值；未开始 /
  /// 未加入复习返回 null）。
  DateTime? fsrsNextDueAt(Question q) => fsrsNextDueByQuestion[q.id];

  /// 是否已到期（FSRS 口径：有下次到期日且已到时间；「仅逾期」
  /// 筛选与行内「逾期 N 天」共用此判定）。
  bool isOverdue(Question q) {
    final due = fsrsNextDueByQuestion[q.id];
    return due != null && !due.isAfter(DateTime.now());
  }

  /// 内容搜索（D-241）：元数据＋题干内容——题名 / 学科 / 文件夹 /
  /// 标签 / 试卷 / 收集日期 / 知识点 / 错误类型＋题干 OCR 文字
  /// （sliceText）/ 选项文字（optionContents 的值）/ 答案 / 解析 /
  /// 备注。旧口径“只查元数据，永不搜题干”由 Meng 2026-11-22 改掉。
  String searchHaystack(Question q) {
    final cached = searchHaystackById[q.id];
    if (cached != null) return cached;
    return computeSearchHaystack(
      q,
      subjectMap: subjectMap,
      folderMap: folderMap,
      examMap: examMap,
      kpMap: kpMap,
      subjects: subjects,
      folders: folders,
      exams: exams,
      kps: kps,
    );
  }

  static String computeSearchHaystack(
    Question q, {
    required Map<String, Subject> subjectMap,
    required Map<String, Folder> folderMap,
    required Map<String, Exam> examMap,
    required Map<String, KnowledgePoint> kpMap,
    List<Subject> subjects = const [],
    List<Folder> folders = const [],
    List<Exam> exams = const [],
    List<KnowledgePoint> kps = const [],
  }) {
    final subject =
        (subjectMap[q.subjectId] ??
                subjects.firstWhere(
                  (s) => s.id == q.subjectId,
                  orElse: () => Subject.byId(q.subjectId),
                ))
            .name;
    final folderNames = q.folderIds
        .map(
          (id) =>
              (folderMap[id] ??
                      folders.firstWhere(
                        (f) => f.id == id,
                        orElse: () => Folder(id: id, name: '', subjectId: ''),
                      ))
                  .name,
        )
        .where((n) => n.isNotEmpty);
    final examName = q.examId == null
        ? ''
        : (examMap[q.examId!] ??
                  exams.firstWhere(
                    (e) => e.id == q.examId,
                    orElse: () => Exam(id: '', name: ''),
                  ))
              .name;
    final kpNames = q.knowledgePointIds.map(
      (id) =>
          (kpMap[id] ??
                  kps.firstWhere(
                    (k) => k.id == id,
                    orElse: () => const KnowledgePoint(
                      id: '',
                      subjectId: '',
                      chapter: '',
                      name: '',
                    ),
                  ))
              .name,
    );
    final datePadded =
        '${q.createdAt.year}-${q.createdAt.month.toString().padLeft(2, '0')}-${q.createdAt.day.toString().padLeft(2, '0')}';
    // 两种写法都收（SR-P2-45）：搜 2026-11-05 与 2026-11-5 都命中。
    final datePlain =
        '${q.createdAt.year}-${q.createdAt.month}-${q.createdAt.day}';
    return [
      q.title,
      subject,
      ...folderNames,
      ...q.tags,
      examName,
      datePadded,
      datePlain,
      ...kpNames,
      ...q.allCauses,
      // D-241 内容搜索：题干 OCR 文字、选项文字、答案、解析、备注。
      // 二十三批 D-250：题干走统一口径 displayStem（优先 ocrStem、
      // 回退 sliceText），真题题干才搜得到；演示题 sliceText 不变。
      q.displayStem,
      ...?q.optionContents?.values,
      if (q.answer != null) q.answer!,
      if (q.explanation != null) q.explanation!,
      if (q.notes != null) q.notes!,
    ].join(' ').toLowerCase();
  }

  List<Question> filteredAll() {
    var list = questions;
    if (view == WrongbookView.archived) {
      // 书架顶部入口：跨学科归档列表。
      list = list.where((q) => q.isArchived).toList();
    } else if (inBookArchived) {
      // 打开的书里的已归档视图：本学科已归档的题。
      list = list
          .where((q) => q.isArchived && q.subjectId == subjectId)
          .toList();
    } else {
      // 错题本只收已整理过的题；未整理的题在整理工作台排队，不进错题本。
      // FSRS 全量迁移包 4：默认隐藏规则取消——错因全部已解决的题
      // 不再默认隐藏，全部显示。
      list = list.where((q) => q.isOrganized && !q.isArchived).toList();
      if (subjectId != null) {
        list = list.where((q) => q.subjectId == subjectId).toList();
      }
      if (folderId != null) {
        final ids = subtreeIds(folderId!);
        list = list
            .where((q) => q.folderIds.any((id) => ids.contains(id)))
            .toList();
      }
    }
    if (search.trim().isNotEmpty) {
      final kw = search.trim().toLowerCase();
      list = list.where((q) => searchHaystack(q).contains(kw)).toList();
    }
    if (filterExamId != null) {
      list = list.where((q) => q.examId == filterExamId).toList();
    }
    if (filterErrorType != null) {
      list = list.where((q) => q.allCauses.contains(filterErrorType)).toList();
    }
    // 十四批 M1：题型筛选（'' = 待确认 → questionType == null）。
    if (filterQuestionType != null) {
      if (filterQuestionType!.isEmpty) {
        list = list.where((q) => q.questionType == null).toList();
      } else {
        list = list.where((q) => q.questionType == filterQuestionType).toList();
      }
    }
    if (filterCauseName != null) {
      list = list.where((q) => q.allCauses.contains(filterCauseName)).toList();
    }
    if (filterKpIds.isNotEmpty) {
      list = list
          .where(
            (q) => q.knowledgePointIds.any((id) => filterKpIds.contains(id)),
          )
          .toList();
    }
    if (filterTags.isNotEmpty) {
      list = list
          .where((q) => q.tags.any((t) => filterTags.contains(t)))
          .toList();
    }
    if (filterFavorite) {
      list = list.where((q) => q.isFavorite).toList();
    }
    if (filterOverdue) {
      list = list.where((q) => isOverdue(q)).toList();
    }
    if (filterTimeRange != 'all') {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      // “最近一周”= 7 天含今天（SR-P2-45 决定）：age < 7，
      // 不是 age <= 7（那是 8 天）。
      // “最近 30 天”= 30 天含今天（Meng 2026-11-15 决定，与周口径一致）：
      // age < 30，不是 age <= 30（那是 31 天）；报告页“本月”是自然月，不动。
      final limit = filterTimeRange == 'week' ? 7 : 30;
      list = list.where((q) {
        final d = DateTime(
          q.createdAt.year,
          q.createdAt.month,
          q.createdAt.day,
        );
        final age = today.difference(d).inDays;
        return age >= 0 && age < limit;
      }).toList();
    }
    if (view != WrongbookView.archived && !inBookArchived) {
      // FSRS 全量迁移包 4：复习状态筛选（FSRS 卡状态，不再按错因状态）。
      switch (filterReviewStatus) {
        case 'due':
          list = list.where((q) => fsrsStatusKeyOf(q) == 'due').toList();
        case 'notDue':
          list = list.where((q) => fsrsStatusKeyOf(q) == 'notDue').toList();
        case 'notStarted':
          list =
              list.where((q) => fsrsStatusKeyOf(q) == 'notStarted').toList();
        case 'notJoined':
          list =
              list.where((q) => fsrsStatusKeyOf(q) == 'notJoined').toList();
      }
    }
    // 学科首字母（SR-P2-37：按学科名首字算，见 [subjectInitial]，
    // 不再写死数学/英语/其他三档）。
    // FSRS 全量迁移包 4：按 FSRS 下次到期时间排——正序最近到期在前
    //（已到期优先、越逾期越前），倒序最晚到期在前；无下次到期日的题
    //（未加入复习 / 未开始）两个方向都排末尾。
    int dueAsc(Question a, Question b) {
      final da = fsrsNextDueByQuestion[a.id];
      final db = fsrsNextDueByQuestion[b.id];
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return da.compareTo(db);
    }

    int dueDesc(Question a, Question b) {
      final da = fsrsNextDueByQuestion[a.id];
      final db = fsrsNextDueByQuestion[b.id];
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da);
    }
    switch (sort) {
      case 'old':
        list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      case 'subj-asc':
      // 旧值 'subject' 的防御分支：_load 已归一，正常走不到这里；
      // 万一某处直接置了 sort，仍按原意排，不静默回落到时间排序。
      case 'subject':
        list.sort((a, b) {
          final c = subjectKeyCompare(a, b);
          return c != 0 ? c : b.createdAt.compareTo(a.createdAt);
        });
      case 'subj-desc':
        list.sort((a, b) {
          final c = subjectKeyCompare(b, a);
          return c != 0 ? c : b.createdAt.compareTo(a.createdAt);
        });
      case 'due-asc':
        list.sort((a, b) {
          final c = dueAsc(a, b);
          return c != 0 ? c : b.createdAt.compareTo(a.createdAt);
        });
      case 'due-desc':
        list.sort((a, b) {
          final c = dueDesc(a, b);
          return c != 0 ? c : b.createdAt.compareTo(a.createdAt);
        });
      default:
        list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    return list;
  }

  int activeFilterCount() {
    var n = 0;
    if (filterExamId != null) n++;
    if (filterErrorType != null) n++;
    if (filterQuestionType != null) n++;
    if (filterTimeRange != 'all') n++;
    if (filterReviewStatus != 'all') n++;
    if (filterCauseName != null) n++;
    if (filterFavorite) n++;
    if (filterOverdue) n++;
    n += filterTags.length;
    n += filterKpIds.length;
    return n;
  }

  /// 当前范围（学科 / 文件夹子树）里已整理、未归档的题数——不含
  /// 搜索 / 筛选的影响：为 0 才说明范围本身是空的。
  int scopeQuestionCount() {
    final folderIds = folderId == null ? null : subtreeIds(folderId!);
    return questions
        .where(
          (q) =>
              q.isOrganized &&
              !q.isArchived &&
              (subjectId == null || q.subjectId == subjectId) &&
              (folderIds == null ||
                  q.folderIds.any((id) => folderIds.contains(id))),
        )
        .length;
  }

  /// 十九批 A3：当前查找条件（只存非默认值；键见 models.dart 的
  /// SavedSearch 注释）。「＋ 存当前条件」存的就是这份；与某条
  /// 已存查找相等时它的 chip 显示选中态（见 [conditionsEqual]）。
  Map<String, dynamic> currentConditions() {
    final out = <String, dynamic>{};
    if (subjectId != null) out['subjectId'] = subjectId;
    if (folderId != null) out['folderId'] = folderId;
    if (filterCauseName != null) out['cause'] = filterCauseName;
    if (filterReviewStatus != 'all') {
      out['causeStatus'] = filterReviewStatus;
    }
    if (filterExamId != null) out['examId'] = filterExamId;
    if (filterErrorType != null) out['errorType'] = filterErrorType;
    if (filterQuestionType != null) {
      out['questionType'] = filterQuestionType;
    }
    if (filterTimeRange != 'all') out['timeRange'] = filterTimeRange;
    if (filterFavorite) out['favorite'] = true;
    if (filterOverdue) out['overdue'] = true;
    if (filterTags.isNotEmpty) {
      out['tags'] = filterTags.toList()..sort();
    }
    if (filterKpIds.isNotEmpty) {
      out['kpIds'] = filterKpIds.toList()..sort();
    }
    if (search.trim().isNotEmpty) out['search'] = search.trim();
    return out;
  }

  List<Folder> batchFolderOptions() {
    if (subjectId == null) return [];
    return subjectFolders(subjectId!).where((f) => f.id != folderId).toList();
  }

  String folderLabel(Folder f) {
    if (f.parentId == null) return f.name;
    final parent = folders.firstWhere(
      (x) => x.id == f.parentId!,
      orElse: () => Folder(id: '', name: '', subjectId: ''),
    );
    return '${parent.name} / ${f.name}';
  }

  /// 批量操作的安全查找（SR-P2-41）：勾选题可能在两次 load() 间
  /// 被别处删掉/归档过滤掉，`firstWhere` 会抛 StateError 中断整批；
  /// 这里找不到返回 null，调用方计入“已不在列表里，跳过”。
  Question? questionById(String id) {
    for (final q in questions) {
      if (q.id == id) return q;
    }
    return null;
  }

  Folder? folderById(String id) {
    for (final f in folders) {
      if (f.id == id) return f;
    }
    return null;
  }

  /// P3 入口 1：这道题是否已在 FSRS 复习池里（行内标“已在复习”用）。
  bool isInReviewPool(Question q) => fsrsPoolIds.contains(q.id);

  /// P3 入口 1：当前加题选择实际覆盖的题 id（按“全选（仅复习）”
  /// 时的实时筛选重算；显式勾选时只留仍在库里的题）。
  /// 全选口径下筛选变了（键对不上）返回空集——调用方须先经
  /// [reviewSelectionStale] 判断并清空，不隐式扩大范围。
  List<String> reviewEffectiveIds() {
    if (reviewSelectAllFiltered) {
      if (reviewFilterKey != null &&
          reviewFilterKey != conditionsKey(currentConditions())) {
        return const [];
      }
      return filteredAll().map((q) => q.id).toList();
    }
    final existing = questions.map((q) => q.id).toSet();
    return reviewSelected.where(existing.contains).toList();
  }

  /// P3 入口 1：全选口径是否已过期（筛选变了，旧选择不能再用）。
  bool get reviewSelectionStale =>
      reviewSelectAllFiltered &&
      reviewFilterKey != null &&
      reviewFilterKey != conditionsKey(currentConditions());

  /// P3 入口 1：批量条上的已选文案——“已选 N 道”或
  /// “已选 N 道（全部筛选结果）”。
  String reviewSelectionLabel() {
    final n = reviewEffectiveIds().length;
    return reviewSelectAllFiltered
        ? '已选 $n 道（全部筛选结果）'
        : '已选 $n 道';
  }

  // ---------- 学科首字母（SR-P2-37 / SR2-32，原页面同款） ----------
  // FR-08：实现在 `subject_sort.dart`，与整理页共用一份（拼音表 +
  // 首字母 + 拼音串 + 比较）；此处只按学科 id 取名后委托。

  String subjectInitial(String subjectId) =>
      subjectInitialForName(subjectOf(subjectId).name);

  String subjectPinyinKey(String subjectId) =>
      subjectPinyinKeyForName(subjectOf(subjectId).name);

  /// 学科首字母 + 全名拼音首字母串比较（时间平局由调用方另行处理）。
  int subjectKeyCompare(Question a, Question b) => compareSubjectNames(
    subjectOf(a.subjectId).name,
    subjectOf(b.subjectId).name,
  );
}

/// 批量结果汇总提示（SR-P2-41）：成功 / 跨科跳过 / 已不在列表 /
/// 保存失败各计一次，操作完一次说清，不再静默。
String batchResultMessage(
  String action,
  int ok,
  int missing,
  int failed, {
  int skipped = 0,
}) {
  final parts = <String>[];
  if (ok > 0) parts.add('已$action $ok 道');
  if (skipped > 0) parts.add('跳过 $skipped 道其他学科的题');
  if (missing > 0) parts.add('$missing 道已不在列表里，跳过');
  if (failed > 0) parts.add('$failed 道保存失败，请重试');
  return parts.isEmpty ? '没有题被$action' : parts.join('；');
}

/// 加入复习的结果反馈（B11-6，FSRS 全量迁移包2）：加入 N 道、跳过 M 道；
/// M > 0 时写明原因是题已在复习中（在池，不重复建卡）。
/// `showReviewAction` 为真时页面给“开始复习”入口，点它跳复习页 /review。
({String message, bool showReviewAction}) joinReviewResultMessage(
  int joined,
  int skipped,
  int missing,
  int failed,
) {
  final parts = <String>[];
  if (joined > 0) parts.add('已加入复习 $joined 道');
  if (skipped > 0) parts.add('$skipped 道已在复习中，跳过');
  if (missing > 0) parts.add('$missing 道已不在列表里，跳过');
  if (failed > 0) parts.add('$failed 道保存失败，请重试');
  return (
    message: parts.isEmpty ? '没有题被加入复习' : parts.join('；'),
    showReviewAction: joined > 0,
  );
}

/// 取消加入复习的结果反馈（B11-6）：取消 N 道、未加入的跳过 M 道。
String cancelReviewResultMessage(
  int cancelled,
  int skipped,
  int missing,
  int failed,
) {
  final parts = <String>[];
  if (cancelled > 0) parts.add('已取消加入复习 $cancelled 道');
  if (skipped > 0) parts.add('$skipped 道未加入复习，跳过');
  if (missing > 0) parts.add('$missing 道已不在列表里，跳过');
  if (failed > 0) parts.add('$failed 道保存失败，请重试');
  return parts.isEmpty ? '没有题被取消加入复习' : parts.join('；');
}

// ---------- 十九批 A3：查找条件（SavedSearch.conditions 的规约） ----------
//
// 条件 JSON 的键（只存非默认值，见 WrongbookState.currentConditions）：
// subjectId / folderId / cause / causeStatus / examId / errorType /
// questionType / timeRange / favorite / overdue / tags / kpIds / search。
// 其中 causeStatus 是 FSRS 状态键 ∈ due / notDue / notStarted /
// notJoined；旧值 pending / inProgress / solved / recheck 加载时
// 丢弃为全部，不硬映射——旧“已解决”没有 FSRS 等价物；丢弃动作
// 属一次性影响，见终版报告。
// timeRange ∈ week / month（其余值视为未设），tags / kpIds 是
// 字符串列表。未知键丢弃，不抛错（旧版本存的条件也能读）。

/// 条件归一化：只留已知键、去掉空值与非法枚举值；tags / kpIds
/// 去重排序（比较与存库都走归一化后的形状）。
Map<String, dynamic> normalizeConditions(Map<String, dynamic> raw) {
  final out = <String, dynamic>{};
  String? str(String key) {
    final v = raw[key];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  void putStr(String key) {
    final v = str(key);
    if (v != null) out[key] = v;
  }

  putStr('subjectId');
  putStr('folderId');
  putStr('cause');
  putStr('examId');
  putStr('errorType');
  putStr('questionType');
  putStr('search');
  final causeStatus = str('causeStatus');
  if (causeStatus != null &&
      const {'due', 'notDue', 'notStarted', 'notJoined'}.contains(
        causeStatus,
      )) {
    out['causeStatus'] = causeStatus;
  }
  final timeRange = str('timeRange');
  if (timeRange != null && const {'week', 'month'}.contains(timeRange)) {
    out['timeRange'] = timeRange;
  }
  if (raw['favorite'] == true) out['favorite'] = true;
  if (raw['overdue'] == true) out['overdue'] = true;
  for (final key in ['tags', 'kpIds']) {
    final v = raw[key];
    if (v is List) {
      final list = v
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      if (list.isNotEmpty) out[key] = list;
    }
  }
  return out;
}

/// 条件比较键：键排序后的 JSON（tags / kpIds 已在归一化里排序）。
/// 当前条件与某条已存查找相等时，它的 chip 显示选中态。
String conditionsKey(Map<String, dynamic> conditions) {
  final norm = normalizeConditions(conditions);
  final sorted = Map.fromEntries(
    norm.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
  );
  return jsonEncode(sorted);
}

/// 两份条件是否相等（归一化后比较，与键顺序 / 多余键无关）。
bool conditionsEqual(
  Map<String, dynamic> a,
  Map<String, dynamic> b,
) => conditionsKey(a) == conditionsKey(b);

/// 把一份条件应用到状态上（返回新状态，不改原状态）：
/// 落到列表视图（view=list），范围（学科 / 文件夹）与筛选全部按
/// 条件重设（条件里没有的项回到默认：跨学科、全部、无筛选），
/// 回第 1 页、清空批量勾选（与 applyFilterChange 同款）。
/// folderId 有、subjectId 缺时按文件夹反查学科；文件夹找不到了
/// （被删）则 folderId 一并丢弃，不带失效 id 进列表。
WrongbookState stateWithConditions(
  WrongbookState base,
  Map<String, dynamic> conditions,
) {
  final c = normalizeConditions(conditions);
  String? subjectId = c['subjectId'] as String?;
  String? folderId = c['folderId'] as String?;
  if (folderId != null && subjectId == null) {
    final folder = base.folderById(folderId);
    subjectId = folder?.subjectId;
    if (subjectId == null) folderId = null;
  }
  return base.copyWith(
    view: WrongbookView.list,
    subjectId: subjectId,
    folderId: folderId,
    search: (c['search'] as String?) ?? '',
    filterExamId: c['examId'] as String?,
    filterErrorType: c['errorType'] as String?,
    filterQuestionType: c['questionType'] as String?,
    filterTimeRange: (c['timeRange'] as String?) ?? 'all',
    filterReviewStatus: (c['causeStatus'] as String?) ?? 'all',
    filterCauseName: c['cause'] as String?,
    filterFavorite: (c['favorite'] as bool?) ?? false,
    filterOverdue: (c['overdue'] as bool?) ?? false,
    filterTags: {...(c['tags'] as List<String>?) ?? const <String>[]},
    filterKpIds: {...(c['kpIds'] as List<String>?) ?? const <String>[]},
    page: 0,
    selected: const <String>{},
    reviewSelected: const <String>{},
    reviewSelectAllFiltered: false,
    reviewFilterKey: null,
    inBookArchived: false,
  );
}

/// 按一份条件对给定数据计题（命令面板各条目的 hint 计数用）：
/// 用给定数据拼一个临时列表态，走同一份 filteredAll()，计数与
/// 点进去看到的结果数一致。FSRS 状态筛选要 FSRS 数据：调用方
/// 把池内 id 与下次到期表一起传进来（不传按全部未加入复习计）。
int countQuestionsForConditions({
  required List<Question> questions,
  required List<Subject> subjects,
  required List<Folder> folders,
  required List<Exam> exams,
  required List<KnowledgePoint> kps,
  required Map<String, List<CauseRecord>> recordsByQ,
  required Map<String, dynamic> conditions,
  Set<String> fsrsPoolIds = const {},
  Map<String, DateTime> fsrsNextDueByQuestion = const {},
}) {
  final base = WrongbookState(
    questions: questions,
    subjects: subjects,
    folders: folders,
    exams: exams,
    kps: kps,
    recordsByQ: recordsByQ,
    fsrsPoolIds: fsrsPoolIds,
    fsrsNextDueByQuestion: fsrsNextDueByQuestion,
    view: WrongbookView.list,
  );
  return stateWithConditions(base, conditions).filteredAll().length;
}

/// 错题本页业务逻辑 + 业务数据（ARCH-PLAN-A 第 2 阶段：原
/// `wrongbook_page.dart` 的 `_WrongbookPageState` 里调 `repo` 的部分
/// 原样迁入；页面只留 widget 与本地交互状态）。
///
/// 拿库的方式与 `SettingsNotifier` 一致：经
/// `ref.read(repositoryProvider)` 拿——测试注入见
/// `docs/ui-replication/A-READING-GUIDE.md`（`ProviderContainer.test`
/// + `repositoryProvider.overrideWithValue`）。
class WrongbookNotifier extends Notifier<WrongbookState> {
  QuestionRepository get _repo => ref.read(repositoryProvider);

  bool _disposed = false;

  @override
  WrongbookState build() {
    ref.onDispose(() => _disposed = true);
    unawaited(load());
    // 初始落点（原 `initState` 的一部分）：二十三批 D-250 恢复
    // 2026-11-16 条件落点（十九批 A5 的“恒落 L1 列表”已废）：
    // 带错因 / 知识点 / 文件夹筛选进来 → 带筛选的列表（D-50：
    // 筛选优先于学科——报告深链路带学科 + 错因 / 知识点进来时
    // 直达已筛选列表，学科只定列表的范围；详情页右栏「打开列表 ›」
    // 带文件夹 + 学科进来时同款，落到按该文件夹筛选的列表）；
    // 只带学科进来 → 目录页；都不带 → 书架。
    // `load()` 只写数据字段，不动视图 / 范围 / 筛选字段，
    // 所以先读后读不影响最终状态。
    final initial = ref.read(wrongbookInitialProvider);
    var view = WrongbookView.shelf;
    if (initial.filterCause != null ||
        initial.filterKnowledgePointId != null ||
        initial.filterFolderId != null) {
      view = WrongbookView.list;
    } else if (initial.subjectId != null) {
      view = WrongbookView.directory;
    }
    return WrongbookState(
      view: view,
      subjectId: initial.subjectId,
      folderId: initial.filterFolderId,
      filterCauseName: initial.filterCause,
      filterKpIds: initial.filterKnowledgePointId == null
          ? const {}
          : {initial.filterKnowledgePointId!},
    );
  }

  /// 纯界面字段改动（悬停、展开、分页、搜索词等）：调用方用
  /// `copyWith` 描述新状态；业务动作走具名方法。
  void update(WrongbookState Function(WrongbookState current) f) {
    state = f(state);
  }

  /// 首读与每次写库后重读（与原来页面的 `_load` 同口径）：
  /// 读库失败不一直转圈（SR-P2-48），出错误横幅 + 重试入口，
  /// 已加载过内容时留住旧内容（`loadError` 态由页面按 `hasLoaded`
  /// 分两种画法）。视图 / 范围 / 筛选 / 选择等会话字段只在
  /// 首次读到设置默认值时初始化一次，之后重读不再覆盖
  ///（B2 leftover：从详情返回、批量操作、点星等刷新后不弹回默认视图）。
  Future<void> load() async {
    // D-42：build() 的 microtask 首查可能在页面已离开、Provider 已销毁后
    // 才跑——先判 _disposed 再碰 ref；repo / scheduler 入口处捕获一次，
    // 之后不再 ref.read。
    if (_disposed) return;
    final repo = _repo;
    final scheduler = ref.read(reviewSchedulerProvider);
    try {
      final subjects = await repo.subjects();
      final questions = await repo.all(includeArchived: true);
      final folders = await repo.folders();
      final exams = await repo.exams();
      final tags = await repo.tags();
      final kps = await repo.knowledgePoints();
      // 2026-11-25 口径迁移 §2.1/§4 第 1 项：封面统计不再读旧口径
      // `subjectCounts()`（要复习/待复查/已解决），改读 FSRS 到期数
      // + 待整理数，与首页学科行同一口径。`subjectCounts()` 已随
      // 2026-11-26 面 C 删除。
      final dueCounts = await repo.fsrsDueCountsBySubject(
        scheduler: scheduler,
      );
      final pendingOrganizeCounts = await repo.pendingOrganizeBySubject();
      final records = await repo.causeRecords();
      final settings = await repo.settings();
      // 十九批 A3：已存查找同批读回（repo 层读失败兜底空列表，
      // 不拖垮列表加载）。
      final saved = await repo.savedSearches();
      final byQ = <String, List<CauseRecord>>{};
      for (final r in records) {
        (byQ[r.questionId] ??= []).add(r);
      }
      if (_disposed) return;
      // P3 入口 1：读已在 FSRS 池里的题 id（行内“已在复习”标记用）。
      // 读不到（旧库 / Fake 未覆盖）时按空集处理，不拖垮列表加载。
      Set<String> poolIds;
      try {
        poolIds = await repo.fsrsPoolQuestionIds();
      } catch (_) {
        poolIds = const {};
      }
      // FSRS 全量迁移包 4：读已开始正式复习的题 → 下次到期时间
      //（pill / 筛选 / 排序用；读不到按空表，状态回落为未加入复习 /
      // 未开始，不拖垮列表加载）。
      Map<String, DateTime> nextDueByQ;
      try {
        nextDueByQ = await repo.fsrsNextDueByQuestion(scheduler: scheduler);
      } catch (_) {
        nextDueByQ = const {};
      }
      final existingIds = questions.map((q) => q.id).toSet();
      // P4 深链路（D 项，方案 b）：initial 只带文件夹、不带学科时，
      // build() 里 folders 还没读到、反查做不了；首读拿到 folders 后
      // 在这里按 stateWithConditions 同款规则反查一次：找到 → 补
      // subjectId，仍落文件夹列表（标题即“学科 · 文件夹”）；
      // 找不到（文件夹已删）→ 丢 folderId、回书架。只在首读做：
      // 之后 load() 是刷新，不动用户已选的范围；学科已带时不动。
      final firstLoad = !state.hasLoaded;
      var resolvedSubjectId = state.subjectId;
      String? resolvedFolderId = state.folderId;
      var resolvedView = state.view;
      if (firstLoad && resolvedFolderId != null && resolvedSubjectId == null) {
        Folder? folder;
        for (final f in folders) {
          if (f.id == resolvedFolderId) {
            folder = f;
            break;
          }
        }
        if (folder != null) {
          resolvedSubjectId = folder.subjectId;
        } else {
          resolvedFolderId = null;
          resolvedView = WrongbookView.shelf;
        }
      }
      final prunedReview = state.reviewSelectAllFiltered
          ? state.reviewSelected
          : state.reviewSelected.intersection(existingIds);
      // SR2-34：错误类型筛选的当前值可能在详情页删题后失效——选项 =
      // 固定错因 + 现存题的全部错因；唯一带某自定义错因的题被删后，
      // 旧值不在选项里，直接喂给 DropdownButton 会断言。无效时回落
      // 到 null（“全部”）。
      String? filterErrorType = state.filterErrorType;
      if (filterErrorType != null) {
        final validTypes = <String>{...ErrorTypes.fixed};
        for (final q in questions) {
          validTypes.addAll(q.allCauses);
        }
        if (!validTypes.contains(filterErrorType)) {
          filterErrorType = null;
        }
      }
      // 设置值先归一再用：旧库里可能存着 SR-P0-2 之前的 'subject'，
      // 列表下拉没有这一项，直接喂给 DropdownButton 会在 debug 下断言。
      final sort = AppSettings.normalizeWrongbookSort(settings.wrongbookSort);
      final subjectMap = {for (final s in subjects) s.id: s};
      final folderMap = {for (final f in folders) f.id: f};
      final examMap = {for (final e in exams) e.id: e};
      final kpMap = {for (final k in kps) k.id: k};
      final searchHaystackById = {
        for (final q in questions)
          q.id: WrongbookState.computeSearchHaystack(
            q,
            subjectMap: subjectMap,
            folderMap: folderMap,
            examMap: examMap,
            kpMap: kpMap,
          ),
      };
      state = state.copyWith(
        subjects: subjects,
        questions: questions,
        folders: folders,
        exams: exams,
        allTags: tags,
        kps: kps,
        subjectMap: subjectMap,
        folderMap: folderMap,
        examMap: examMap,
        kpMap: kpMap,
        searchHaystackById: searchHaystackById,
        dueCounts: dueCounts,
        pendingOrganizeCounts: pendingOrganizeCounts,
        recordsByQ: byQ,
        // P4 深链路：首读反查结果（非首读 / 无需反查时等于原值）。
        view: resolvedView,
        subjectId: resolvedSubjectId,
        folderId: resolvedFolderId,
        filterErrorType: filterErrorType,
        // 十六批 B（D-190）：导出勾选只收敛已不存在的题（删题 / 恢复
        // 后重读），不因筛选 / 分页变化而丢。
        exportSelected: state.exportSelected.intersection(
          questions.map((q) => q.id).toSet(),
        ),
        reviewSelected: prunedReview,
        fsrsPoolIds: poolIds,
        fsrsNextDueByQuestion: nextDueByQ,
        pageSize: state.pageSizeInitialized
            ? state.pageSize
            : settings.pageSize,
        pageSizeInitialized: true,
        viewMode: state.viewModeInitialized
            ? state.viewMode
            : settings.wrongbookView,
        viewModeInitialized: true,
        sort: state.sortInitialized ? state.sort : sort,
        sortInitialized: true,
        savedSearches: saved,
        loading: false,
        loadError: false,
        hasLoaded: true,
      );
    } catch (_) {
      if (_disposed) return;
      state = state.copyWith(
        loading: false,
        loadError: true,
        errorDismissed: false,
      );
    }
  }

  Future<void> retryLoad() async {
    state = state.copyWith(loading: true, loadError: false);
    await load();
  }

  void dismissLoadError() {
    state = state.copyWith(errorDismissed: true);
  }

  // ---------- 导航与范围 ----------

  /// 清搜索与筛选（不包排序：进另一科 / 文件夹只清搜索与筛选，
  /// 排序保留当前值；文件夹 / 学科是列表的归属范围，不是筛选，不清）。
  /// 输入框控制器由页面自己清（见页面 `_clearFilters`）。
  void clearFilters() {
    state = state.copyWith(
      search: '',
      filterExamId: null,
      filterErrorType: null,
      filterQuestionType: null,
      filterTimeRange: 'all',
      filterReviewStatus: 'all',
      filterCauseName: null,
      filterFavorite: false,
      filterOverdue: false,
      filterTags: const {},
      filterKpIds: const {},
      page: 0,
      selected: const {},
      // P3 入口 1：清筛选 = 清加题选择（范围变了不隐式保留旧范围）。
      reviewSelected: const {},
      reviewSelectAllFiltered: false,
      reviewFilterKey: null,
    );
  }

  /// “重置”按钮：清搜索与筛选，排序固定回时间新→旧
  ///（SR-P2-58 决定 (a)），不是设置默认值。
  void resetFilters() {
    clearFilters();
    state = state.copyWith(sort: 'new');
  }

  void openList({String? subjectId, required String? folderId}) {
    // 进另一科 / 另一文件夹时，上一范围的搜索与筛选不清零会带过来
    //（SR-P2-44），所以范围变化时清掉；同科同文件夹重进也清。
    clearFilters();
    state = state.copyWith(
      subjectId: subjectId ?? state.subjectId,
      folderId: folderId,
      view: WrongbookView.list,
      page: 0,
      selected: const {},
      batchMode: false,
      inBookArchived: false,
      // 十九批 A5：跨视图导航时关筛选面板（面板只属于列表页内；
      // 不关时经面板进书架再回列表，面板还开着）。
      filterOpen: false,
    );
  }

  void openDirectory(String subjectId) {
    clearFilters();
    state = state.copyWith(
      subjectId: subjectId,
      view: WrongbookView.directory,
      // 展开状态不记住：每次进目录都先收起。
      expandedFolders: const {},
      folderSearch: '',
      selectingMove: false,
      moveSelection: const {},
      // SR2-7：换科时移动目标一并复位，不带上一科文件夹的 id 进新科。
      moveTargetId: '__top__',
      renamingId: null,
      draggingId: null,
      dragOverKey: null,
      filterOpen: false,
    );
  }

  void openShelf() {
    clearFilters();
    state = state.copyWith(
      view: WrongbookView.shelf,
      subjectId: null,
      folderId: null,
      shelfPage: 0,
      inBookArchived: false,
      // SR2-7：回书架时移动目标一并复位。
      moveTargetId: '__top__',
      filterOpen: false,
    );
  }

  // ---------- 筛选（改筛选后：回第 1 页，勾选只保留仍在当前结果里的题） ----------

  /// 筛选变化后：回第 1 页，勾选只保留仍在当前结果里的题
  ///（HTML `viewNotebook` 的 fkey 逻辑）。
  void applyFilterChange() {
    final ids = state.filteredAll().map((q) => q.id).toSet();
    state = state.copyWith(selected: state.selected.intersection(ids), page: 0);
    _pruneReviewSelection();
  }

  /// P3 入口 1：筛选/搜索变化后收敛加题选择——显式勾选只留仍在
  /// 当前筛选结果里的题；“全选（仅复习）”口径下筛选键变了就
  /// 清空旧选择（不隐式扩大范围），键没变则保留。
  void _pruneReviewSelection() {
    if (state.reviewSelectAllFiltered) {
      if (state.reviewSelectionStale) {
        state = state.copyWith(
          reviewSelected: const {},
          reviewSelectAllFiltered: false,
          reviewFilterKey: null,
        );
      }
      return;
    }
    if (state.reviewSelected.isEmpty) return;
    final ids = state.filteredAll().map((q) => q.id).toSet();
    state = state.copyWith(
      reviewSelected: state.reviewSelected.intersection(ids),
    );
  }

  void setSearch(String v) {
    state = state.copyWith(search: v, page: 0);
    _pruneReviewSelection();
  }

  void setFolderSearch(String v) {
    state = state.copyWith(folderSearch: v);
  }

  void setFilterExamId(String? v) {
    state = state.copyWith(filterExamId: v);
    applyFilterChange();
  }

  void setFilterErrorType(String? v) {
    state = state.copyWith(filterErrorType: v);
    applyFilterChange();
  }

  /// 十四批 M1：题型筛选（null = 全部；'' = 只看待确认）。
  void setFilterQuestionType(String? v) {
    state = state.copyWith(filterQuestionType: v);
    applyFilterChange();
  }

  void setFilterTimeRange(String v) {
    state = state.copyWith(filterTimeRange: v);
    applyFilterChange();
  }

  void setFilterReviewStatus(String v) {
    state = state.copyWith(filterReviewStatus: v);
    applyFilterChange();
  }

  void setFilterCauseName(String? v) {
    state = state.copyWith(filterCauseName: v);
    applyFilterChange();
  }

  void toggleFilterTag(String t) {
    final tags = {...state.filterTags};
    if (tags.contains(t)) {
      tags.remove(t);
    } else {
      tags.add(t);
    }
    state = state.copyWith(filterTags: tags);
    applyFilterChange();
  }

  void removeFilterKpId(String kpId) {
    state = state.copyWith(filterKpIds: {...state.filterKpIds}..remove(kpId));
    applyFilterChange();
  }

  void clearFilterCauseName() {
    state = state.copyWith(filterCauseName: null);
    applyFilterChange();
  }

  void toggleFilterFavorite() {
    state = state.copyWith(filterFavorite: !state.filterFavorite);
    applyFilterChange();
  }

  void toggleFilterOverdue() {
    state = state.copyWith(filterOverdue: !state.filterOverdue);
    applyFilterChange();
  }

  void toggleInBookArchived() {
    state = state.copyWith(
      inBookArchived: !state.inBookArchived,
      page: 0,
      selected: const {},
      batchMode: false,
    );
  }

  void setSort(String v) {
    state = state.copyWith(sort: v, page: 0);
  }

  void setPageSize(int v) {
    state = state.copyWith(pageSize: v, page: 0);
  }

  void setViewMode(String v) {
    state = state.copyWith(viewMode: v);
  }

  // ---------- 十九批 A3：我的查找 / 最近搜过 ----------

  /// 应用一份查找条件（saved chip / 最近搜过 chip / 命令面板条目
  /// 共用）：范围与筛选按条件重设（见 [stateWithConditions]），
  /// 落到列表视图；[label] 非空时把这次查找记入「最近搜过」
  ///（最新在前，最多 4 条，同名同条件去重后顶到最前）。
  void applySearchConditions(
    Map<String, dynamic> conditions, {
    String? label,
  }) {
    state = stateWithConditions(state, conditions);
    if (label != null) recordRecentSearch(label, conditions);
  }

  /// 应用一条已存查找（chip 点按）：条件 + 名字都取自该条。
  void applySavedSearch(SavedSearch saved) {
    applySearchConditions(saved.conditions, label: saved.name);
  }

  /// 记一次最近搜过（label 为显示名，如关键词本身 / chip 名）。
  /// 空条件（全部题目）不记；同 label 同条件去重后顶到最前；
  /// 只留最新 4 条。
  void recordRecentSearch(
    String label,
    Map<String, dynamic> conditions,
  ) {
    final name = label.trim();
    if (name.isEmpty) return;
    final norm = normalizeConditions(conditions);
    if (norm.isEmpty) return;
    final key = conditionsKey(norm);
    final entry = SavedSearch(
      id: 'recent:$name',
      name: name,
      conditions: norm,
      createdAt: DateTime.now(),
    );
    final rest = state.recentSearches
        .where(
          (s) => !(s.name == name && conditionsKey(s.conditions) == key),
        )
        .toList();
    state = state.copyWith(
      recentSearches: [entry, ...rest].take(4).toList(),
    );
  }

  /// 大搜索框回车：把关键词记入最近搜过（只记关键词条件）。
  void recordKeywordSearch(String keyword) {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    recordRecentSearch(kw, {'search': kw});
  }

  /// 存当前条件为一条「我的查找」：名字由调用方（命名对话框）给，
  /// 空名返回提示、不写库；成功返回 null，页面弹 toast。
  /// 存完即出现在 state.savedSearches 最前面（最新在前）。
  Future<String?> saveCurrentSearch(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '先给这次查找起个名字';
    final search = SavedSearch(
      id: newEntityId('ss'),
      name: trimmed,
      conditions: state.currentConditions(),
      createdAt: DateTime.now(),
    );
    await _repo.saveSavedSearch(search);
    state = state.copyWith(
      savedSearches: [search, ...state.savedSearches],
    );
    return null;
  }

  /// 删一条已存查找（chip 上的小 ×，无确认；删了可重存）。
  Future<void> deleteSavedSearch(String id) async {
    await _repo.deleteSavedSearch(id);
    state = state.copyWith(
      savedSearches: state.savedSearches.where((s) => s.id != id).toList(),
    );
  }

  // ---------- 选择与批量模式 ----------

  /// 批量全选 / 全不选（复选框与「全选（整理、复习、删除）」文案共用）。
  /// P3 入口 1：行内勾选是通用批量选择与加题选择的共同入口——
  /// 两套选择在此同步（勾选即“当前选择范围”，两处按钮都作用于它），
  /// 与导出选择（exportSelected）始终分开、互斥。
  /// “全选（仅复习）”口径（[selectReviewAllFiltered]）是加题
  /// 专用的，不动通用批量选择；显式点选任一复选框即退回显式口径。
  void toggleSelectAll(List<Question> all) {
    final selInList = all.where((q) => state.selected.contains(q.id)).length;
    if (all.isNotEmpty && selInList == all.length) {
      state = state.copyWith(
        selected: const {},
        reviewSelected: const {},
        reviewSelectAllFiltered: false,
        reviewFilterKey: null,
      );
    } else {
      final ids = {...state.selected, ...all.map((q) => q.id)};
      state = state.copyWith(
        selected: ids,
        reviewSelected: {...state.reviewSelected, ...all.map((q) => q.id)},
        reviewSelectAllFiltered: false,
        reviewFilterKey: null,
      );
    }
  }

  void toggleSelected(String id, bool selected) {
    final next = {...state.selected};
    if (selected) {
      next.add(id);
    } else {
      next.remove(id);
    }
    // P3 入口 1：与通用批量选择同步（见 [toggleSelectAll]）。
    final reviewNext = {...state.reviewSelected};
    if (selected) {
      reviewNext.add(id);
    } else {
      reviewNext.remove(id);
    }
    state = state.copyWith(
      selected: next,
      reviewSelected: reviewNext,
      reviewSelectAllFiltered: false,
      reviewFilterKey: null,
    );
  }

  // ---------- P3 入口 1：加入复习的独立选择与批量动作 ----------

  /// 行首 Checkbox 切换（加题选择，与批量 selected / 导出互斥，
  /// 不动另两套）。显式勾选时“全选（仅复习）”口径自动退回
  /// 显式口径（两者不能同时成立）。
  void toggleReviewSelected(String id, bool selected) {
    final next = {...state.reviewSelected};
    if (selected) {
      next.add(id);
    } else {
      next.remove(id);
    }
    state = state.copyWith(
      reviewSelected: next,
      reviewSelectAllFiltered: false,
      reviewFilterKey: null,
    );
  }

  /// “勾选当前页（仅复习）”：把当页题 id 加进显式勾选（已勾的不重复计）。
  void selectReviewPage(List<Question> pageItems) {
    state = state.copyWith(
      reviewSelected: {...state.reviewSelected, ...pageItems.map((q) => q.id)},
      reviewSelectAllFiltered: false,
      reviewFilterKey: null,
    );
  }

  /// “全选（仅复习）”：选择范围 = 当前筛选的全部题（不限当前页），
  /// 数量按当时筛选实时算；确认时重验（见 [joinReviewFsrs]）。
  /// 记下当时的筛选键，筛选变了即过期清空（见 [_pruneReviewSelection]）。
  void selectReviewAllFiltered() {
    state = state.copyWith(
      reviewSelected: const {},
      reviewSelectAllFiltered: true,
      reviewFilterKey: conditionsKey(state.currentConditions()),
    );
  }

  /// 清空加题选择（“清除选择”/退出批量时调）。
  void clearReviewSelection() {
    state = state.copyWith(
      reviewSelected: const {},
      reviewSelectAllFiltered: false,
      reviewFilterKey: null,
    );
  }

  /// 当前加题选择解析出的题（全选口径过期时返回空列表 + stale=true，
  /// 调用方须请用户重新确认，不直接用旧快照）。
  ({List<Question> questions, int missing, bool stale})
  resolveReviewSelection() {
    if (state.reviewSelectionStale) {
      return (questions: const [], missing: 0, stale: true);
    }
    final qs = <Question>[];
    var missing = 0;
    for (final id in state.reviewEffectiveIds()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
      } else {
        qs.add(q);
      }
    }
    return (questions: qs, missing: missing, stale: false);
  }

  /// P3 入口 1“加入复习”：对当前选择范围批量入池（共用
  /// [QuestionRepository.joinFsrsPool]，已在池的自动跳过、不建第二张卡）。
  /// 返回文案 + 是否给“开始复习”入口；做完清空加题选择并重读池内标记。
  Future<({String message, bool showReviewAction})> joinReviewFsrs() async {
    final resolved = resolveReviewSelection();
    if (resolved.stale) {
      clearReviewSelection();
      return (
        message: '筛选条件变了，之前的全选已清空，请重新选择',
        showReviewAction: false,
      );
    }
    final repo = _repo;
    final scheduler = ref.read(reviewSchedulerProvider);
    final result = await repo.joinFsrsPool(
      questions: resolved.questions,
      scheduler: scheduler,
    );
    clearReviewSelection();
    await load();
    final outcome = FsrsBatchOutcome(
      added: result.added,
      skipped: result.skipped,
      failed: result.failed,
      missing: resolved.missing,
    );
    return (
      message: fsrsBatchMessage(outcome),
      showReviewAction: result.added > 0,
    );
  }

  /// P3 入口 1“全部加入复习”：作用域 = 当前筛选出的全部题（与
  /// 旧“全部加入复习”同口径，不限当前页、不用先勾选），先记为
  /// “全选（仅复习）”口径再入池（确认时重验当时筛选）。
  Future<({String message, bool showReviewAction})>
  joinReviewFsrsAll() async {
    selectReviewAllFiltered();
    return joinReviewFsrs();
  }

  /// P3 入口 1“立即专项练习”：返回当前选择范围的题 id（只练不排，
  /// 不调 initializeQuestion、不建 FSRS 卡）。空选择时返回空列表，
  /// 页面不跳转；会话是否被已有未完成正式复习会话挡住，由复习页
  /// 的 startPracticeWithIds 按单行表 review_state 判定。
  List<String> practiceIdsFromReviewSelection() {
    if (state.reviewSelectionStale) return const [];
    return state.reviewEffectiveIds();
  }

  // ---------- 导出勾选（十六批 B，D-190） ----------

  /// 导出勾选一题：已选则取消，未选则加入。
  ///
  /// 50 道硬上限（M1-DESIGN §2 第 1 点，复用
  /// [checkSelectionCap]）：点选第 51 道时拒绝，返回
  /// “单次最多导出 50 道题”，本次选择不变；成功返回 null。
  /// 换筛选 / 翻页不经过这里，不丢已选（见 [applyFilterChange]：
  /// 只收敛批量 [selected]，不动 exportSelected）。
  String? toggleExportSelected(String id) {
    final next = {...state.exportSelected};
    if (next.contains(id)) {
      next.remove(id);
    } else {
      final cap = checkSelectionCap([...next, id]);
      if (!cap.allowed) return cap.reason;
      next.add(id);
    }
    state = state.copyWith(exportSelected: next);
    return null;
  }

  /// 导出勾选里去掉一题（汇总清单里的逐个取消用）。
  void removeExportSelected(String id) {
    if (!state.exportSelected.contains(id)) return;
    state = state.copyWith(
      exportSelected: {...state.exportSelected}..remove(id),
    );
  }

  /// 清空导出勾选（导出成功后、用户点“清除选择”时调）。
  void clearExportSelected() {
    if (state.exportSelected.isEmpty) return;
    state = state.copyWith(exportSelected: const {});
  }

  // ---------- 文件夹操作 ----------

  /// 新增文件夹。调用方传输入框里的名字；空名、重名只返回提示，
  /// 不写库、不重读。成功返回 null，页面清输入框。
  Future<String?> addFolder({String? parentId, required String name}) async {
    final subjectId = state.subjectId;
    if (subjectId == null) return null;
    if (name.isEmpty) return '先写文件夹名称';
    // D-42：repo 入口处捕获一次（预检与保存跨多次 await，`on StateError`
    // 接不住 UnmountedRefException——中途切页销毁 Provider 后再
    // ref.read 会抛到调用方）。
    final repo = _repo;
    final siblings = parentId == null
        ? state.topFolders(subjectId)
        : state.subFolders(parentId);
    // SR-P2-36：整科判重——同一学科下任何层级已有同名文件夹都拦下，
    // 不只同层兄弟。
    if (await repo.folderNameExistsInSubject(subjectId, name)) {
      return '已经有了这个文件夹';
    }
    final maxOrder = siblings.isEmpty
        ? 0
        : siblings.map((f) => f.sortOrder).reduce((a, b) => a > b ? a : b);
    try {
      await repo.saveFolder(
        Folder(
          id: 'folder-$subjectId-${DateTime.now().millisecondsSinceEpoch}',
          name: name,
          subjectId: subjectId,
          parentId: parentId,
          sortOrder: maxOrder + 10,
        ),
      );
    } on StateError {
      // upsertFolder 的最后一道防线：预检与保存之间被别处抢建同名时
      // 也只提示“已经有了”，不当未知错误报。
      return '已经有了这个文件夹';
    }
    await load();
    return null;
  }

  /// 文件夹改名。调用方先做“空名或同名则关框、无提示”的检查；
  /// 这里只做整科判重 + 写库。成功返回 null，页面关改名框；
  /// 重名返回提示，改名框保持打开、让用户换个名字。
  Future<String?> saveRename(Folder f, String name) async {
    // D-42：repo 入口处捕获一次（见 addFolder）。
    final repo = _repo;
    // SR-P2-36：整科判重——改名后同一学科下任何层级都不能有同名
    // （自身除外）。
    if (await repo.folderNameExistsInSubject(
      f.subjectId,
      name,
      excludeId: f.id,
    )) {
      return '已经有了这个文件夹';
    }
    try {
      await repo.saveFolder(
        Folder(
          id: f.id,
          name: name,
          subjectId: f.subjectId,
          parentId: f.parentId,
          sortOrder: f.sortOrder,
        ),
      );
    } on StateError {
      return '已经有了这个文件夹';
    }
    await load();
    return null;
  }

  Future<void> deleteFolderConfirmed(Folder f) async {
    await _repo.deleteFolder(f);
    // SR2-7：删掉的可能是移动条正选中的目标；复位，下次开移动条不再
    // 拿已删的 id 当下拉值。
    state = state.copyWith(moveTargetId: '__top__');
    await load();
  }

  /// 移动文件夹（HTML `tocMoveFolder` 的禁则）：
  /// 已在目标处；不能移到自己 / 自己子文件夹下面；
  /// 带子文件夹的一级文件夹不能再放进别的文件夹（只留一层）；
  /// SR-P2-36：同一学科下已有同名文件夹（不论层级，自身除外）。
  /// 返回 null 表示成功，否则返回拦下的原因。
  Future<String?> moveOneFolder(Folder f, String? targetParentId) async {
    if (f.parentId == targetParentId) return '已经在那里了';
    // D-42：repo 入口处捕获一次（见 addFolder）。
    final repo = _repo;
    if (targetParentId != null) {
      if (targetParentId == f.id ||
          state.subtreeIds(f.id).contains(targetParentId)) {
        return '不能移到自己下面';
      }
      // SR2-7：目标可能在选定后被删（或来自已换走的学科），无 orElse 的
      // firstWhere 会抛 StateError 中断整批；找不到按“目标不存在”返回。
      final target = state.folderById(targetParentId);
      if (target == null || target.subjectId != f.subjectId) {
        return '目标文件夹找不到了';
      }
      if (target.parentId != null) return '子文件夹只能有一层';
      if (state.subFolders(f.id).isNotEmpty) {
        return '「${f.name}」下面还有子文件夹，只留一层，不能再放进别的文件夹里';
      }
    }
    // SR-P2-36：整科判重——移入/移回时，同一学科下任何层级已有同名
    // 文件夹（自身除外）都拦下，不只看目标那一层。
    if (await repo.folderNameExistsInSubject(
      f.subjectId,
      f.name,
      excludeId: f.id,
    )) {
      return '同一学科下已经有同名文件夹「${f.name}」了';
    }
    final siblings = targetParentId == null
        ? state.topFolders(f.subjectId)
        : state.subFolders(targetParentId);
    final maxOrder = siblings.isEmpty
        ? 0
        : siblings.map((x) => x.sortOrder).reduce((a, b) => a > b ? a : b);
    try {
      await repo.saveFolder(
        Folder(
          id: f.id,
          name: f.name,
          subjectId: f.subjectId,
          parentId: targetParentId,
          sortOrder: maxOrder + 10,
        ),
      );
    } on StateError {
      // upsertFolder 的最后一道防线：返回拦下原因，不当未知错误报。
      return '同一学科下已经有同名文件夹「${f.name}」了';
    }
    return null;
  }

  /// 勾选移动：父级也被勾选时，子文件夹跟着父级一起走、不重复处理
  ///（HTML `data-nb-toc-move` 的处理）。返回汇总提示，页面弹出。
  Future<String> moveSelected() async {
    final subjectId = state.subjectId;
    if (subjectId == null) return '先勾选要移动的文件夹';
    final picked = state.folders
        .where((f) => state.moveSelection.contains(f.id))
        .toList();
    if (picked.isEmpty) return '先勾选要移动的文件夹';
    final effective = picked
        .where(
          (f) =>
              f.parentId == null || !state.moveSelection.contains(f.parentId),
        )
        .toList();
    // SR2-7：下拉显示的值与实际移动的目标取同一口径——_moveTargetId
    // 陈旧（换科 / 删目标后）时按下拉回落到顶层，不按旧 id 移动。
    final effectiveTargetId =
        state.moveTargetId == '__top__' ||
            state.topFolders(subjectId).any((f) => f.id == state.moveTargetId)
        ? state.moveTargetId
        : '__top__';
    final targetParentId = effectiveTargetId == '__top__'
        ? null
        : effectiveTargetId;
    var okN = 0;
    final fails = <String>[];
    for (final f in effective) {
      final msg = await moveOneFolder(f, targetParentId);
      if (msg == null) {
        okN++;
      } else {
        fails.add('「${f.name}」：$msg');
      }
    }
    state = state.copyWith(
      selectingMove: false,
      moveSelection: const {},
      expandedFolders: targetParentId != null && okN > 0
          ? {...state.expandedFolders, targetParentId}
          : state.expandedFolders,
    );
    await load();
    return '${okN > 0 ? '已移动 $okN 个文件夹（里面的题跟着一起走）' : '没有文件夹被移动'}${fails.isEmpty ? '' : '；${fails.join('；')}'}';
  }

  /// 同层调顺序（拖到两行之间；HTML `tocReorderFolder` 的等效做法）。
  /// 缝隙下标是“删除前”的位置（SR-P2-42）：往下拖时先删被拖行再插，
  /// 目标下标须减 1，否则多移一位。失败返回提示，成功返回 null。
  Future<String?> reorderFolder(
    Folder dragged,
    String? parentId,
    int toIndex,
  ) async {
    final subjectId = state.subjectId;
    if (subjectId == null) return null;
    if (dragged.parentId != parentId) return null;
    final siblings = parentId == null
        ? state.topFolders(subjectId)
        : state.subFolders(parentId);
    final fromIndex = siblings.indexWhere((f) => f.id == dragged.id);
    if (fromIndex < 0) return null;
    siblings.removeAt(fromIndex);
    var idx = toIndex;
    if (idx > fromIndex) idx -= 1;
    idx = idx.clamp(0, siblings.length);
    siblings.insert(idx, dragged);
    // D-42：repo 入口处捕获一次（`on StateError` 接不住
    // UnmountedRefException）；一次调顺序只发一个事件（scope 合并）。
    final repo = _repo;
    // SR-P2-36 防线：调顺序不改名，正常情况下不会触发 upsertFolder 的
    // 整科同名把关；若库里已有遗留重名，只提示、不崩页。
    try {
      await DataChangeBus.instance.scope(() async {
        for (var i = 0; i < siblings.length; i++) {
          await repo.saveFolder(
            Folder(
              id: siblings[i].id,
              name: siblings[i].name,
              subjectId: siblings[i].subjectId,
              parentId: siblings[i].parentId,
              sortOrder: i * 10,
            ),
          );
        }
      });
    } on StateError {
      return '已经有了这个文件夹';
    }
    await load();
    return null;
  }

  /// 拖放落点处理（HTML `tocDropMode` / `tocApplyDrop`）：
  /// - 拖到「全部题目」上：子文件夹移回顶层；顶层文件夹排到最前面。
  /// - 拖到文件夹行上：移进去当它的子文件夹（拖到子文件夹行上时，
  ///   落在其父文件夹下面）；已在里面时不动。
  /// - 拖到两行之间：同层调顺序；缝隙只接受同层拖拽。
  /// 返回要弹的提示（null 表示静默成功）。
  Future<String?> applyDrop(
    Folder dragged,
    Folder? target,
    FolderDropKind kind,
  ) async {
    if (kind == FolderDropKind.promote) {
      if (dragged.parentId != null) {
        final msg = await moveOneFolder(dragged, null);
        await load();
        return msg ?? '已把「${dragged.name}」移回顶层（里面的题跟着一起走）';
      } else {
        return reorderFolder(dragged, null, 0);
      }
    }
    if (target == null) return null;
    if (kind == FolderDropKind.into) {
      final targetParent = target.parentId ?? target.id;
      if (dragged.parentId == targetParent) return null;
      final msg = await moveOneFolder(dragged, targetParent);
      if (msg == null) {
        state = state.copyWith(
          expandedFolders: {...state.expandedFolders, targetParent},
        );
      }
      await load();
      return msg;
    }
    return null;
  }

  // ---------- 批量操作（返回汇总提示，页面弹出；成功后清选择并重读） ----------

  /// 批量加标签：`newName` 非空时先新建标签（与学科管理页同一禁令：
  /// 含 , 或 | 的标签名直接拦截，不入库）。`picked` 为空且无新建
  /// 时静默返回 null（不重读、不提示，与原来一致）。
  /// P1-C1：整批一事务（见 [QuestionRepository.saveQuestionsBatch]，
  /// 与批量删除 FR-37 同口径）——新标签与逐题保存同一事务，整体
  /// 成功则 okN 全计，整体失败则 failed 全计、库里一道都不改
  /// （新标签也不入库），不再是逐题事务 + 部分保存。
  Future<String?> batchAddTag({
    required Set<String> picked,
    String? newName,
  }) async {
    // D-42 + Stage 4：repo 入口处捕获一次；批量提交只发一个事件
    //（saveQuestionsBatch 成功后自发一次合并事件，不再另包 scope）。
    final repo = _repo;
    final allPicked = {...picked};
    if (newName != null && newName.isNotEmpty) {
      if (hasBannedNameSeparator(newName)) return '不能含逗号或竖线';
      allPicked.add(newName);
    }
    if (allPicked.isEmpty) return null;
    final toSave = <Question>[];
    var missing = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
        continue;
      }
      final merged = {...q.tags, ...allPicked}.toList();
      toSave.add(q.copyWith(tags: merged));
    }
    var okN = 0;
    var failed = 0;
    try {
      await repo.saveQuestionsBatch(
        toSave,
        newTagName: (newName != null && newName.isNotEmpty) ? newName : null,
      );
      okN = toSave.length;
    } catch (_) {
      failed = toSave.length;
    }
    state = state.copyWith(selected: const {});
    await load();
    return batchResultMessage('加标签', okN, missing, failed);
  }

  /// 批量移入文件夹。`targetId` 由页面解析（下拉当前值）；
  /// 在文件夹里进来时是“移入”（离开当前文件夹），
  /// 在「全部题目」进来时是“加入”（保留原有文件夹）。
  /// P1-C1：整批一事务，与批量删除 FR-37 同口径——整体成功则 okN
  /// 全计，整体失败则 failed 全计、库里一道都不动。
  Future<String> batchMoveToFolder(String targetId) async {
    final target = state.folderById(targetId);
    if (target == null) return '目标文件夹找不到了';
    // D-42 + Stage 4：repo 入口处捕获一次；批量提交只发一个事件。
    final repo = _repo;
    final toSave = <Question>[];
    var missing = 0;
    var skipped = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
        continue;
      }
      // 跨学科勾选（从错因/知识点筛选进的跨学科列表）：目标文件夹
      // 是当前科的，其他科的题移不进去，计入跳过并提示（SR-P2-41），
      // 不再静默清空选择。
      if (q.subjectId != target.subjectId) {
        skipped++;
        continue;
      }
      var ids = q.folderIds.toList();
      if (state.folderId != null) ids.remove(state.folderId);
      if (!ids.contains(target.id)) ids.add(target.id);
      toSave.add(q.copyWith(folderIds: ids));
    }
    var okN = 0;
    var failed = 0;
    try {
      await repo.saveQuestionsBatch(toSave);
      okN = toSave.length;
    } catch (_) {
      failed = toSave.length;
    }
    state = state.copyWith(selected: const {});
    await load();
    return batchResultMessage('移入文件夹', okN, missing, failed, skipped: skipped);
  }

  /// P1-C1：整批一事务，与批量删除 FR-37 同口径。
  Future<String?> batchMoveOut() async {
    if (state.folderId == null) return null;
    // D-42 + Stage 4：repo 入口处捕获一次；批量提交只发一个事件。
    final repo = _repo;
    final toSave = <Question>[];
    var missing = 0;
    var okN = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
        continue;
      }
      if (!q.folderIds.contains(state.folderId)) {
        okN++;
        continue;
      }
      toSave.add(
        q.copyWith(
          folderIds: q.folderIds.where((x) => x != state.folderId).toList(),
        ),
      );
    }
    var failed = 0;
    try {
      await repo.saveQuestionsBatch(toSave);
      okN += toSave.length;
    } catch (_) {
      failed = toSave.length;
    }
    state = state.copyWith(selected: const {});
    await load();
    return batchResultMessage('移出文件夹', okN, missing, failed);
  }

  /// P1-C1：整批一事务，与批量删除 FR-37 同口径。
  Future<String> batchFavorite() async {
    // D-42 + Stage 4：repo 入口处捕获一次；批量提交只发一个事件。
    final repo = _repo;
    final toSave = <Question>[];
    var missing = 0;
    var okN = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
        continue;
      }
      if (q.isFavorite) {
        okN++;
        continue;
      }
      toSave.add(q.copyWith(isFavorite: true));
    }
    var failed = 0;
    try {
      await repo.saveQuestionsBatch(toSave);
      okN += toSave.length;
    } catch (_) {
      failed = toSave.length;
    }
    state = state.copyWith(selected: const {});
    await load();
    return batchResultMessage('收藏', okN, missing, failed);
  }

  /// P1-C1：整批一事务，与批量删除 FR-37 同口径。
  Future<String> batchArchive() async {
    // D-42 + Stage 4：repo 入口处捕获一次；批量提交只发一个事件。
    final repo = _repo;
    final toSave = <Question>[];
    var missing = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
        continue;
      }
      toSave.add(q.copyWith(isArchived: true));
    }
    var okN = 0;
    var failed = 0;
    try {
      await repo.saveQuestionsBatch(toSave);
      okN = toSave.length;
    } catch (_) {
      failed = toSave.length;
    }
    state = state.copyWith(selected: const {});
    await load();
    return batchResultMessage('归档', okN, missing, failed);
  }

  /// 批量加入复习（B11-6，勾选版，FSRS 全量迁移包2）：判定与计数
  /// 在 [QuestionRepository.joinReviewBatch] 里（已在池的题跳过，
  /// 不在池的入池建卡；无错因的题也可加）；加完给“开始复习”入口，
  /// 点它跳复习页 /review。
  Future<({String message, bool showReviewAction})>
  batchJoinReviewSelected() async {
    final qs = <Question>[];
    var missing = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
      } else {
        qs.add(q);
      }
    }
    final result = await _repo.joinReviewBatch(
      qs,
      scheduler: ref.read(reviewSchedulerProvider),
    );
    state = state.copyWith(selected: const {});
    await load();
    return joinReviewResultMessage(
      result.joined,
      result.skipped,
      missing,
      result.failed,
    );
  }

  /// 全部加入（B11-6）：作用域 = 当前筛选出的全部题（`all` 是
  /// [WrongbookState.filteredAll] 的结果，与“全选（整理、复习、删除）”同口径），
  /// 不是全库，也不限当前页；不用先勾选。
  Future<({String message, bool showReviewAction})> batchJoinReviewAll(
    List<Question> all,
  ) async {
    final result = await _repo.joinReviewBatch(
      all,
      scheduler: ref.read(reviewSchedulerProvider),
    );
    state = state.copyWith(selected: const {});
    await load();
    return joinReviewResultMessage(
      result.joined,
      result.skipped,
      0,
      result.failed,
    );
  }

  /// 批量取消加入复习（B11-6，勾选版）：与详情页单个取消同语义——
  /// 只把 review_joined 置回 false，错因记录保留，重加入可恢复；
  /// 本来就没加入的题计入跳过。
  Future<String> batchCancelReviewSelected() async {
    final qs = <Question>[];
    var missing = 0;
    final effectiveIds = state.reviewEffectiveIds();
    final targetIds = effectiveIds.isNotEmpty
        ? effectiveIds
        : state.selected.toList();
    for (final id in targetIds) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
      } else {
        qs.add(q);
      }
    }
    final result = await _repo.cancelReviewBatch(qs);
    clearReviewSelection();
    state = state.copyWith(selected: const {});
    await load();
    return cancelReviewResultMessage(
      result.cancelled,
      result.skipped,
      missing,
      result.failed,
    );
  }

  /// FR-37（Meng 裁决口径 (b)）：批量删除整批一个事务——先在 state 里
  /// 分出已不在列表的题（missing），其余一次调 `repo.deleteQuestions`
  /// （数据层整批事务）；整体成功则 okN 全计，整体失败则 failed 全计、
  /// 库里一道都不删（中途失败整批回滚，不再是逐题事务 + 部分删除）。
  Future<String> batchDeleteConfirmed() async {
    // D-42 + Stage 4：repo 入口处捕获一次；批量提交只发一个事件
    // （deleteQuestionsBatch 成功后自发一次合并事件，不再另包 scope）。
    final repo = _repo;
    final qs = <Question>[];
    var missing = 0;
    for (final id in state.selected.toList()) {
      final q = state.questionById(id);
      if (q == null) {
        missing++;
      } else {
        qs.add(q);
      }
    }
    var okN = 0;
    var failed = 0;
    try {
      await repo.deleteQuestions(qs);
      okN = qs.length;
    } catch (_) {
      failed = qs.length;
    }
    state = state.copyWith(selected: const {});
    await load();
    return batchResultMessage('删除', okN, missing, failed);
  }

  Future<void> toggleFavorite(Question q) async {
    await _repo.toggleFavorite(q);
    await load();
  }

  Future<void> restoreArchived(Question q) async {
    await _repo.archive(q, archived: false);
    await load();
  }
}
