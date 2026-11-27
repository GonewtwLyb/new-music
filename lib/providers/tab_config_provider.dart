import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/platform_capabilities.dart';
import '../core/build_flags.dart';
import '../core/source/source_capabilities.dart';
import '../core/source/source_manager.dart';
import '../core/source/source_mode.dart';
import '../data/repositories/settings_repository.dart';
import '../services/kugou_api/kugou_api_client.dart';

/// 主页 Tab 配置项。
///
/// [id] 唯一标识，[label] 显示名称，[isRemovable] 是否允许隐藏。
/// "我的"页面（user）不允许隐藏，保证用户始终有入口进入设置/登录。
///
/// [pinnedTitle] 该 tab 的页面标题是否**左对齐**（= M3 顶栏惯例、无返回键）。
/// 这是"一级页面"的唯一判据来源：页面 AppBar 用
/// `centerPageTitle(context, tabId: …)` 决定对齐，悬浮播放器等外壳逻辑用
/// [isPrimaryNavPage] 读同一个字段决定"不回缩/是否用悬浮底栏"。
/// **两处必须一致**：给页面 AppBar 新增或去掉 `tabId:` 时，同步改这里，
/// 否则标题对齐与播放器形态会互相矛盾。
class TabItem {
  final String id;
  final String label;
  final bool isRemovable;
  final bool pinnedTitle;

  const TabItem({
    required this.id,
    required this.label,
    this.isRemovable = true,
    this.pinnedTitle = false,
  });

  TabItem copyWith({
    String? id,
    String? label,
    bool? isRemovable,
    bool? pinnedTitle,
  }) {
    return TabItem(
      id: id ?? this.id,
      label: label ?? this.label,
      isRemovable: isRemovable ?? this.isRemovable,
      pinnedTitle: pinnedTitle ?? this.pinnedTitle,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is TabItem && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

/// 默认 Tab 定义（与 app.dart _MainLayout._pages 顺序对应）。
///
/// `pinnedTitle: true` 的那几个，其页面 AppBar 必须真的传了对应 `tabId`
/// （见各页 `centerPageTitle` / `ScrollAwareAppBar(tabId:)`）：
/// 目前左对齐的是 discover / launchpad / favorites / user，加可选的 fm 与 settings；
/// 本地音乐同样是固定导航入口；排行榜、搜索等标题居中的页面不标。
const List<TabItem> kDefaultTabs = [
  TabItem(id: 'discover', label: '发现', pinnedTitle: true),
  TabItem(id: 'favorites', label: '收藏', pinnedTitle: true),
  TabItem(id: 'launchpad', label: 'LaunchPad', pinnedTitle: true),
  TabItem(id: 'library', label: '本地音乐', pinnedTitle: true),
  TabItem(id: 'user', label: '我的', isRemovable: false, pinnedTitle: true),
];

/// 可选 Tab（默认隐藏，需在设置页手动开启）。
const List<TabItem> kOptionalTabs = [
  TabItem(id: 'fm', label: '私人FM', pinnedTitle: true), // 原默认（私人FM），现改为可选
  TabItem(id: 'coverflow', label: '封面流'),
  TabItem(id: 'search', label: '搜索'),
  TabItem(id: 'charts', label: '排行榜'),
  // 换源模式的独立歌单入口；酷狗模式不引入（见 TabConfigProvider._availableTabs）。
  TabItem(id: 'playlists', label: '歌单'),
  TabItem(id: 'ip', label: '编辑精选'),
  TabItem(id: 'recognition', label: '听歌识曲'),
  TabItem(id: 'audiobook', label: '听书'),
  TabItem(id: 'scene', label: '场景音乐'),
  TabItem(id: 'channel', label: '频道'),
  TabItem(id: 'sheet', label: '曲谱'),
  TabItem(id: 'brush', label: '刷刷'),
  TabItem(id: 'listen_together', label: '一起听'),
  // 标准版设置只从“我的”进入，避免作为主页 Tab 破坏车机面板生命周期。
  if (kTvBuild) TabItem(id: 'settings', label: '设置', pinnedTitle: true),
];

/// 换源模式默认底栏（顺序即显示顺序）：发现、歌单、搜索、我的。
///
/// 换源模式的主路径是「搜索/歌单 → 播放」，因此默认只保留这四个入口；
/// 其余 Tab（收藏、LaunchPad、本地音乐等）仍可在「主页管理」里手动开启。
const List<String> kScriptDefaultTabIds = [
  'discover',
  'playlists',
  'search',
  'user',
];

/// 所有可用 Tab（默认显示 + 可选）。
///
/// **平台过滤**：听歌识别依赖 Android 麦克风采集 + RMS 分析链路，
/// 桌面端（Windows/macOS/Linux）点进去只会得到一个不工作的页面。
/// 故在**源头**就剔除 —— 设置页「主页管理」、底部导航、LaunchPad 托盘
/// 共用本列表，一处过滤三处生效；持久化的旧顺序里若含 recognition
/// 也会被 [_rebuildVisible] 顺带忽略。
final List<TabItem> kAllAvailableTabs = [
  ...kDefaultTabs,
  ...kOptionalTabs.where(
    (t) => t.id != 'recognition' || supportsSongRecognition,
  ),
];

/// 换源模式下仍依赖酷狗账号才能工作的 Tab（频道/电台、私人 FM、一起听）。
/// 未登录时点进去只会弹「请先登录」，因此从主页 / LaunchPad / 管理列表一并隐藏。
const Set<String> kScriptLoginRequiredTabs = {
  'fm',
  'channel',
  'listen_together',
};

/// 某个 Tab 在指定模式下是否可用：来源能力 ∩ 登录态。
bool isTabAvailableIn(TabItem tab, SourceMode mode) {
  if (!tabSupportsCaps(tab.id, SourceManager.instance.capabilities)) {
    return false;
  }
  if (mode == SourceMode.script &&
      kScriptLoginRequiredTabs.contains(tab.id) &&
      !KugouApiClient().isLoggedIn) {
    return false;
  }
  return true;
}

/// 管理主页底部导航 Tab 的显示/隐藏和排序。
///
/// 三层过滤：平台（[kAllAvailableTabs] 源头）∩ 来源能力
/// （[tabSupportsCaps]）∩ 用户隐藏（[_hiddenTabs]）。
/// 每个音源模式独立记忆布局。
class TabConfigProvider extends ChangeNotifier {
  final SettingsRepository _repo = SettingsRepository();

  /// 当前生效的 tab 列表（已排序、已过滤隐藏项）。
  List<TabItem> _visibleTabs = List.from(kDefaultTabs);

  /// 所有 tab 的完整排序（含隐藏项），用于设置页展示。
  List<TabItem> _allTabs = List.from(kAllAvailableTabs);

  /// 隐藏的 tab id 集合。可选 Tab 默认隐藏。
  Set<String> _hiddenTabs = {
    for (final t in kOptionalTabs) t.id,
  };

  SourceMode _mode = SourceMode.kugou;
  bool _loading = false;

  List<TabItem> get visibleTabs => _visibleTabs;
  List<TabItem> get allTabs => _allTabs;
  Set<String> get hiddenTabs => _hiddenTabs;
  SourceMode get sourceMode => _mode;

  /// 当前模式下可用的 Tab 全集。「歌单」是换源模式专属入口，
  /// 酷狗模式不引入，保持原有模块列表完全不变。
  List<TabItem> get _availableTabs => _mode == SourceMode.script
      ? kAllAvailableTabs
      : kAllAvailableTabs.where((t) => t.id != 'playlists').toList();

  /// 该 Tab 在当前模式 / 能力 / 登录态下是否可用。
  /// LaunchPad、主页管理、底部导航共用这一判据，避免三处口径不一致。
  bool isTabAvailable(TabItem tab) => isTabAvailableIn(tab, _mode);

  /// 当前模式下「默认可见」的 Tab。
  /// 酷狗模式沿用 [kDefaultTabs]；换源模式固定为「发现、歌单、搜索、我的」。
  bool _defaultVisible(TabItem tab) {
    if (_mode == SourceMode.script) {
      return kScriptDefaultTabIds.contains(tab.id);
    }
    return kDefaultTabs.any((t) => t.id == tab.id);
  }

  /// 默认布局顺序：换源模式把四个默认入口排在最前，其余 Tab 追加在后
  /// （保持隐藏，供「主页管理」里按需开启）。
  List<TabItem> _defaultOrderedTabs() {
    if (_mode != SourceMode.script) return List.from(_availableTabs);
    final byId = {for (final t in _availableTabs) t.id: t};
    final ordered = <TabItem>[
      for (final id in kScriptDefaultTabIds)
        if (byId[id] != null) byId[id]!,
    ];
    for (final tab in _availableTabs) {
      if (!ordered.any((t) => t.id == tab.id)) ordered.add(tab);
    }
    return ordered;
  }

  /// 默认隐藏集合：当前模式下所有「非默认可见」的 Tab。
  Set<String> _defaultHiddenTabs() => {
        for (final tab in _availableTabs)
          if (!_defaultVisible(tab)) tab.id,
      };

  /// 换源模式底栏布局版本。
  static const int _scriptTabLayoutVersion = 1;

  /// 换源模式旧布局一次性迁移为「发现、歌单、搜索、我的」。
  ///
  /// 只在首次进入换源模式时执行，之后用户的自定义布局会被尊重。
  /// 返回 true 表示已迁移并完成持久化，调用方无需再读旧配置。
  Future<bool> _migrateScriptLayoutIfNeeded() async {
    if (_mode != SourceMode.script) return false;
    if (await _repo.getScriptTabLayoutVersion() >= _scriptTabLayoutVersion) {
      return false;
    }
    _allTabs = _defaultOrderedTabs();
    _hiddenTabs = _defaultHiddenTabs();
    _rebuildVisible();
    notifyListeners();
    await _repo.setTabOrder(
      _allTabs.map((t) => t.id).toList(),
      mode: _mode.name,
    );
    await _repo.setHiddenTabs(_hiddenTabs, mode: _mode.name);
    await _repo.setScriptTabLayoutVersion(_scriptTabLayoutVersion);
    return true;
  }

  late final Future<void> settingsReady;

  TabConfigProvider() {
    SourceManager.instance.addListener(_onSourceChanged);
    settingsReady = _load();
  }

  Future<void> _load() async {
    _loading = true;
    try {
      await SourceManager.instance.ensureInitialized();
      // 登录态由 Keystore/prefs 异步恢复；先等它就绪，避免启动时把
      // 「需要登录的模块」误判为不可用而隐藏，且本会话不再自动出现。
      await KugouApiClient().isLoggedInWhenReady();
      _mode = SourceManager.instance.mode;

      final order = await _repo.getTabOrder(mode: _mode.name);
      final hidden = await _repo.getHiddenTabs(mode: _mode.name);
      _hiddenTabs = hidden;

      // 0d5851d 将收藏移入默认 Tab，但旧版本已经把 favorites 持久化在
      // 隐藏集合中；同时本地音乐的默认显示状态也曾在多个版本间切换。
      // 只执行一次迁移，恢复这两个默认入口，同时保留用户后续的手动配置。
      const tabConfigMigrationVersion = 1;
      if (_mode == SourceMode.kugou &&
          await _repo.getTabConfigMigrationVersion() <
              tabConfigMigrationVersion) {
        _hiddenTabs
          ..remove('favorites')
          ..remove('library');
        await _repo.setHiddenTabs(_hiddenTabs, mode: _mode.name);
        await _repo.setTabConfigMigrationVersion(tabConfigMigrationVersion);
      }

      // 换源模式的旧布局只重置一次，之后尊重用户在「主页管理」里的自定义。
      if (await _migrateScriptLayoutIfNeeded()) return;

      if (order != null && order.isNotEmpty) {
        // 按持久化顺序重排
        final ordered = <TabItem>[];
        for (final id in order) {
          final tab = _availableTabs.where((t) => t.id == id).firstOrNull;
          if (tab != null) ordered.add(tab);
        }
        // 补充新增的 tab（版本更新可能新增 tab）。
        // 新增 tab 一律默认隐藏，避免老用户升级后突然多出 Tab；
        // 默认 Tab 升级后保持默认显示。
        // 若用户此前主动打开过（toggleTabVisibility 会写 order 使其
        // 包含该 tab，从而不会走到这个分支），则保持可见。
        for (final tab in _availableTabs) {
          if (!ordered.any((t) => t.id == tab.id)) {
            ordered.add(tab);
            if (!_defaultVisible(tab)) {
              _hiddenTabs.add(tab.id);
            }
          }
        }
        _allTabs = ordered;
      } else {
        // 新用户 / 未自定义：按当前模式的默认布局。
        _allTabs = _defaultOrderedTabs();
        _hiddenTabs = _defaultHiddenTabs();
      }

      _rebuildVisible();
      notifyListeners();
      // 持久化更新后的 hidden，确保新 Tab 的默认隐藏状态被保存。
      await _repo.setHiddenTabs(_hiddenTabs, mode: _mode.name);
    } catch (_) {
    } finally {
      _loading = false;
    }
  }

  void _onSourceChanged() {
    if (_loading) return;
    final next = SourceManager.instance.mode;
    if (next != _mode) {
      _mode = next;
      unawaited(_reloadLayoutForMode());
    } else {
      _rebuildVisible();
      notifyListeners();
    }
  }

  Future<void> _reloadLayoutForMode() async {
    if (await _migrateScriptLayoutIfNeeded()) return;
    final order = await _repo.getTabOrder(mode: _mode.name);
    final hidden = await _repo.getHiddenTabs(mode: _mode.name);
    _hiddenTabs = hidden;

    if (order != null && order.isNotEmpty) {
      final ordered = <TabItem>[];
      for (final id in order) {
        final tab = _availableTabs.where((t) => t.id == id).firstOrNull;
        if (tab != null) ordered.add(tab);
      }
      for (final tab in _availableTabs) {
        if (!ordered.any((t) => t.id == tab.id)) ordered.add(tab);
      }
      _allTabs = ordered;
    } else {
      _allTabs = _defaultOrderedTabs();
      _hiddenTabs = _defaultHiddenTabs();
    }

    _rebuildVisible();
    notifyListeners();
  }

  void _rebuildVisible() {
    _visibleTabs = _allTabs
        .where((tab) => !_hiddenTabs.contains(tab.id) && isTabAvailable(tab))
        .toList();

    // 安全兜底：至少保留「我的」，保证始终有设置入口。
    if (_visibleTabs.isEmpty) {
      final fallback = _allTabs.where((tab) => tab.id == 'user').firstOrNull ??
          _allTabs.firstOrNull;
      if (fallback != null) _visibleTabs = [fallback];
    }
  }

  /// 切换某个 tab 的显示/隐藏。
  /// [isRemovable] 为 false 的 tab 不允许隐藏。
  Future<void> toggleTabVisibility(String tabId) async {
    final tab = _allTabs.where((t) => t.id == tabId).firstOrNull;
    if (tab == null || !tab.isRemovable) return;

    if (_hiddenTabs.contains(tabId)) {
      _hiddenTabs.remove(tabId);
      // 显示 tab 时同步持久化顺序：_load() 会把持久化 order 中缺失的
      // tab 当作"新增 tab"重新加回隐藏列表，因此必须让 order 包含该 tab，
      // 否则重启后开关状态被重置（如新增的 audiobook tab）。
      await _repo.setTabOrder(
        _allTabs.map((t) => t.id).toList(),
        mode: _mode.name,
      );
    } else {
      // 不允许隐藏所有可移除 tab（至少保留一个可见）
      final visibleCount = _allTabs
          .where(
            (t) => !_hiddenTabs.contains(t.id) && isTabAvailable(t),
          )
          .length;
      if (visibleCount <= 1) return;
      _hiddenTabs.add(tabId);
    }

    _rebuildVisible();
    notifyListeners();
    await _repo.setHiddenTabs(_hiddenTabs, mode: _mode.name);
  }

  /// 拖拽排序：将 [oldIndex] 位置的 tab 移动到 [newIndex]。
  Future<void> reorderTabs(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _allTabs.length) return;
    if (newIndex < 0 || newIndex > _allTabs.length) return;

    final item = _allTabs.removeAt(oldIndex);
    // ReorderableListView 的 newIndex 在向下拖动时需要 -1
    final adjustedIndex = newIndex > oldIndex ? newIndex - 1 : newIndex;
    _allTabs.insert(adjustedIndex.clamp(0, _allTabs.length), item);

    _rebuildVisible();
    notifyListeners();
    await _repo.setTabOrder(
      _allTabs.map((t) => t.id).toList(),
      mode: _mode.name,
    );
  }

  /// 按「过滤后列表」重排：部分 Tab 因能力/登录态被过滤时，
  /// UI 上的下标与 [_allTabs] 不一致，用 id 映射回真实位置。
  Future<void> reorderTabsByIds(
    List<String> visibleIds,
    int oldIndex,
    int newIndex,
  ) async {
    if (oldIndex < 0 || oldIndex >= visibleIds.length) return;
    if (newIndex < 0 || newIndex > visibleIds.length) return;

    final reordered = List<String>.of(visibleIds);
    final movedId = reordered.removeAt(oldIndex);
    final adjustedIndex = (newIndex > oldIndex ? newIndex - 1 : newIndex)
        .clamp(0, reordered.length);
    reordered.insert(adjustedIndex, movedId);

    // 把重排后的可见顺序填回 [_allTabs] 里原本属于可见 Tab 的槽位，
    // 被过滤掉的 Tab 保持在原位置不动。
    final byId = {for (final t in _allTabs) t.id: t};
    final visible = visibleIds.toSet();
    final rebuilt = <TabItem>[];
    var cursor = 0;
    for (final tab in _allTabs) {
      if (visible.contains(tab.id)) {
        rebuilt.add(byId[reordered[cursor]]!);
        cursor++;
      } else {
        rebuilt.add(tab);
      }
    }
    _allTabs = rebuilt;

    _rebuildVisible();
    notifyListeners();
    await _repo.setTabOrder(
      _allTabs.map((t) => t.id).toList(),
      mode: _mode.name,
    );
  }

  /// 重置为默认配置（只重置当前模式）。
  Future<void> resetToDefault() async {
    _allTabs = _defaultOrderedTabs();
    _hiddenTabs = _defaultHiddenTabs();
    _rebuildVisible();
    notifyListeners();
    await _repo.setTabOrder(
      _allTabs.map((t) => t.id).toList(),
      mode: _mode.name,
    );
    await _repo.setHiddenTabs(_hiddenTabs, mode: _mode.name);
    if (_mode == SourceMode.script) {
      await _repo.setScriptTabLayoutVersion(_scriptTabLayoutVersion);
    }
  }

  /// 根据 tab id 获取其在 visibleTabs 中的索引。
  int visibleIndexOf(String tabId) {
    return _visibleTabs.indexWhere((t) => t.id == tabId);
  }

  @override
  void dispose() {
    SourceManager.instance.removeListener(_onSourceChanged);
    super.dispose();
  }
}
