import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/layout/adaptive_navigator.dart';
import '../../core/source/source_mode_provider.dart';
import '../../core/source/source_manager.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_toast.dart';
import '../../data/models/playlist.dart';
import '../../data/models/song.dart';
import '../../data/repositories/history_repository.dart';
import '../../main.dart' show shortcutPageRequest;
import '../../providers/favorites_provider.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/local_listen_stats_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/tab_config_provider.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../services/netease/netease_account_service.dart';
import '../../sources/lx/lx_catalog.dart';
import '../../sources/lx/lx_platform.dart';
import '../../sources/script/script_models.dart';
import '../../widgets/song_list_item.dart';
import '../playlist/playlist_page.dart';
import '../playlist/playlist_songs_loader.dart';
import '../settings/settings_page.dart';
import '../source_manager/source_settings_page.dart';
import 'netease_login_sheet.dart';
import 'play_history_page.dart';

/// 换源模式下的「我的」页。
///
/// 版式参考主流音乐 App：「我的」只放个人内容（头像、数据、快捷入口、
/// 我喜欢的音乐、平台歌单）；音源管理 / 设置这类配置项折叠进左上角菜单，
/// 不再占用正文列表。
class ScriptUserCenterPage extends StatefulWidget {
  const ScriptUserCenterPage({super.key});

  @override
  State<ScriptUserCenterPage> createState() => _ScriptUserCenterPageState();
}

class _ScriptUserCenterPageState extends State<ScriptUserCenterPage> {
  /// 侧栏（抽屉）开关句柄：左上角按钮直接 openDrawer。
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 歌单区当前 Tab：0 = 我的歌单，1 = 最近播放，2 = 推荐歌单。
  int _playlistTab = 0;

  /// 「我的歌单」子 Tab：0 = 近期，1 = 创建，2 = 收藏。
  int _myPlaylistTab = 0;

  /// 账号歌单（创建 / 收藏），供「我的歌单」分组使用。
  List<KugouPlaylistBrief> _myPlaylists = const [];
  bool _myPlaylistsLoading = false;

  /// 歌单最近访问时间戳（key = globalCollectionId/id），用于「近期」排序。
  final Map<String, int> _playlistAccessOrder = <String, int>{};

  /// 最近播放（换源模式读本机 `HistoryRepository`，与播放历史页「在线」同源）。
  List<Song> _recentSongs = const [];
  bool _recentLoading = false;

  /// 正在拉取歌曲准备起播的歌单 id（行尾按钮换成转圈）。
  final Set<String> _playingPlaylistIds = <String>{};

  // ==================== 网易云账号（换源模式 Cookie 登录） ====================
  /// 当前登录网易云账号的歌单（我的歌单页用）。
  List<NeteasePlaylist> _neteasePlaylists = const [];
  bool _neteasePlaylistsLoading = false;

  /// 网易云每日推荐歌曲。
  List<Song> _dailyRecommendSongs = const [];
  bool _dailyRecommendLoading = false;

  @override
  void initState() {
    super.initState();
    NeteaseAccountService.instance.addListener(_onNeteaseChanged);
    unawaited(NeteaseAccountService.instance.init());
    // 歌单列表与搜索/歌单页共用 Provider 缓存，缺失时补拉一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final kugou = context.read<KugouProvider>();
      if (kugou.playlistList.isEmpty) kugou.getPlaylist();
      _loadRecent();
      unawaited(_loadPlaylistAccessOrder());
      unawaited(_loadMyPlaylists());
      // 听歌时长来自本地统计（未加载时 overview 全 0，这里补一次加载）。
      unawaited(context.read<LocalListenStatsProvider>().load());
      if (NeteaseAccountService.instance.isLoggedIn) {
        unawaited(_loadNeteasePlaylists());
        unawaited(_loadDailyRecommend());
      }
    });
  }

  @override
  void dispose() {
    NeteaseAccountService.instance.removeListener(_onNeteaseChanged);
    super.dispose();
  }

  /// 网易云登录态变化时刷新页面并重新拉取账号数据。
  void _onNeteaseChanged() {
    if (!mounted) return;
    setState(() {});
    final svc = NeteaseAccountService.instance;
    if (svc.isLoggedIn) {
      unawaited(_loadNeteasePlaylists(force: true));
      unawaited(_loadDailyRecommend(force: true));
    } else {
      setState(() {
        _neteasePlaylists = const [];
        _dailyRecommendSongs = const [];
      });
    }
  }

  /// 读取最近播放：换源模式下的在线播放记录由本机仓库维护，不依赖登录。
  Future<void> _loadRecent({bool force = false}) async {
    if (_recentLoading && !force) return;
    if (mounted) setState(() => _recentLoading = true);
    try {
      final songs = await HistoryRepository().getHistory();
      if (!mounted) return;
      setState(() {
        _recentSongs = songs.take(8).toList();
        _recentLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _recentLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<SourceManager>();
    final active = manager.activeScript;
    final artwork = context.select<PlayerProvider, String?>(
      (p) => p.currentSong?.artworkUri,
    );
    final favoriteCount = context.select<FavoritesProvider, int>(
      (p) => p.favorites.length,
    );
    final localCount = context.select<LibraryProvider, int>(
      (p) => p.songs.length,
    );
    final playlistCount = context.select<KugouProvider, int>(
      (p) => p.playlistList.length,
    );
    // 本地累计听歌时长（毫秒），统计行「小时」用。
    final playedMs = context.watch<LocalListenStatsProvider>().overview.playedMs;

    return Scaffold(
      key: _scaffoldKey,
      extendBodyBehindAppBar: true,
      drawer: _buildDrawer(context, active),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.menu),
          tooltip: '设置与音源管理',
          onPressed: () => _scaffoldKey.currentState?.openDrawer(),
        ),
        title: _buildSourcePill(context, active),
        actions: [
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: '搜索',
            onPressed: () => _switchTab('search'),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          _buildBackground(context, artwork),
          ListView(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.lg,
              MediaQuery.of(context).padding.top + kToolbarHeight + 8,
              AppSpacing.lg,
              AppSpacing.xl,
            ),
            children: [
              _buildProfileCard(
                context,
                active,
                localCount,
                favoriteCount,
                playlistCount,
                playedMs,
              ),
              const Gap(AppSpacing.lg),
              _buildQuickActions(context),
              const Gap(AppSpacing.sm),
              _buildLikedCard(context, favoriteCount),
              const Gap(AppSpacing.md),
              _buildPlaylistSection(context),
            ],
          ),
        ],
      ),
    );
  }

  /// 顶部中间的音源胶囊：显示当前脚本音源，点击进入音源管理。
  Widget _buildSourcePill(BuildContext context, ScriptManifest? active) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final label = active == null ? '未启用音源' : active.name;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: () => _showSourceSwitcher(context),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: 6,
        ),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.4)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_horiz, size: 14, color: cs.onSurfaceVariant),
            const Gap(4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 150),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tt.labelMedium?.copyWith(color: cs.onSurface),
              ),
            ),
            const Gap(2),
            Icon(Icons.expand_more, size: 14, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  /// 点击音源胶囊：弹出已导入音源列表，直接选择切换（末尾保留音源管理入口）。
  Future<void> _showSourceSwitcher(BuildContext context) async {
    final manager = SourceManager.instance;
    await manager.ensureInitialized();
    if (!mounted) return;
    final scripts = manager.scripts;
    if (scripts.isEmpty) {
      // 还没导入音源：直接进管理页导入。
      AdaptiveNav.openDetail(context, (_) => const SourceSettingsPage());
      return;
    }
    final activeId = manager.activeScript?.id;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final cs = Theme.of(sheetContext).colorScheme;
        final tt = Theme.of(sheetContext).textTheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.sm,
              ),
              child: Text('切换音源', style: tt.titleMedium),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final script in scripts)
                    ListTile(
                      leading: Icon(
                        script.id == activeId
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: script.id == activeId
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                      title: Text(script.name),
                      subtitle: Text(
                        [
                          if (script.qualities.isNotEmpty)
                            '最高 ${script.maxQuality.label}',
                          if (script.version.isNotEmpty) 'v${script.version}',
                          if (script.author.isNotEmpty) script.author,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        if (script.id == activeId) return;
                        final switched = await manager.activateScript(
                          script.id,
                        );
                        showToast(
                          switched == null
                              ? '切换失败，请检查音源脚本'
                              : '已切换到 ${switched.name}',
                        );
                      },
                    ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.settings_outlined),
                    title: const Text('音源管理'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      AdaptiveNav.openDetail(
                        context,
                        (_) => const SourceSettingsPage(),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 背景：当前播放封面高斯模糊 + 主题色压暗，保证前景可读。
  Widget _buildBackground(BuildContext context, String? artworkUri) {
    final cs = Theme.of(context).colorScheme;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (artworkUri != null && artworkUri.isNotEmpty)
          Transform.scale(
            scale: 1.2,
            child: ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 48, sigmaY: 48),
              child: CachedNetworkImage(
                imageUrl: artworkUri,
                fit: BoxFit.cover,
                memCacheWidth: 360,
                memCacheHeight: 360,
                errorWidget: (_, _, _) => _gradientFallback(cs),
              ),
            ),
          )
        else
          _gradientFallback(cs),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                cs.surface.withValues(alpha: 0.55),
                cs.surface.withValues(alpha: 0.88),
                cs.surface,
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _gradientFallback(ColorScheme cs) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [cs.primaryContainer, cs.surface],
        ),
      ),
    );
  }

  /// 资料卡：头像 + 名称（带音质徽章）+ 内联统计数据。
  ///
  /// 用半透明圆角卡把头像/名称/数据行包成一块，贴合参考图的版式。
  Widget _buildProfileCard(
    BuildContext context,
    ScriptManifest? active,
    int localCount,
    int favoriteCount,
    int playlistCount,
    int playedMs,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final netease = NeteaseAccountService.instance;
    final loggedIn = netease.isLoggedIn;
    final acc = netease.account;
    final avatarUrl = netease.account?.avatarUrl;
    final hasAvatar = loggedIn && avatarUrl != null && avatarUrl.isNotEmpty;
    final title = loggedIn
        ? (netease.account?.nickname ?? '网易云用户')
        : '点击登录网易云';
    final likedCount = loggedIn ? netease.likedCount : favoriteCount;
    final plCount = loggedIn ? _neteasePlaylists.length : playlistCount;
    // 听歌时长：毫秒 → 小时（四舍五入到整数小时，0 时显示 0）。
    final listenHours = (playedMs / Duration.millisecondsPerHour).round();

    return InkWell(
      borderRadius: AppRadius.lgAll,
      onTap: () => loggedIn
          ? _showNeteaseAccountSheet(context)
          : _openNeteaseLogin(context),
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.28),
          borderRadius: AppRadius.lgAll,
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.28)),
        ),
        child: Column(
          children: [
            Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: cs.surface, width: 3),
                boxShadow: [
                  BoxShadow(
                    color: cs.shadow.withValues(alpha: 0.18),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: ClipOval(
                child: SizedBox(
                  width: 80,
                  height: 80,
                  child: hasAvatar
                      ? CachedNetworkImage(
                          imageUrl: avatarUrl,
                          fit: BoxFit.cover,
                          placeholder: (_, _) => _avatarFallback(cs, loggedIn),
                          errorWidget: (_, _, _) =>
                              _avatarFallback(cs, loggedIn),
                        )
                      : _avatarFallback(cs, loggedIn),
                ),
              ),
            ),
            const Gap(AppSpacing.sm),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const Gap(AppSpacing.xs),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.7),
                    ),
                  ),
                  child: Text(
                    loggedIn
                        ? '网易云'
                        : (active == null ? '未连接' : active.maxQuality.label),
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
            if (!loggedIn) ...[
              const Gap(4),
              Text(
                '登录后可同步我的歌单、每日推荐与喜欢的音乐',
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
            const Gap(AppSpacing.md),
            // 网易云式统计行：登录后展示关注/粉丝/等级，听歌时长始终展示。
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (loggedIn) ...[
                  _inlineStat(context, '${acc?.follows ?? 0}', '关注'),
                  _inlineStat(context, '${acc?.followeds ?? 0}', '粉丝'),
                  _inlineStat(context, 'Lv.${acc?.level ?? 0}', ''),
                ] else ...[
                  _inlineStat(context, '$localCount', '本地'),
                  _inlineStat(context, '$likedCount', '收藏'),
                  _inlineStat(context, '$plCount', '歌单'),
                ],
                _inlineStat(context, '$listenHours', '小时'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 头像占位/加载失败兜底：圆底 + 图标，避免出现空白圆。
  Widget _avatarFallback(ColorScheme cs, bool loggedIn) {
    return Container(
      color: cs.primaryContainer,
      alignment: Alignment.center,
      child: Icon(
        loggedIn ? Icons.music_note : Icons.person_outline,
        size: 40,
        color: cs.onPrimaryContainer,
      ),
    );
  }

  /// 内联统计项：数字加粗 + 浅色单位，横向排布。
  Widget _inlineStat(BuildContext context, String value, String label) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: tt.labelMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (label.isNotEmpty) ...[
          const Gap(4),
          Text(
            label,
            style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ],
    );
  }

  /// 快捷入口：两行四列，只放内容类入口；配置类统一收进左上角菜单。
  Widget _buildQuickActions(BuildContext context) {
    final hasRecognition = kAllAvailableTabs.any((t) => t.id == 'recognition');
    final actions = <Widget>[
      _quickAction(
        context,
        Icons.history,
        '最近播放',
        () => AdaptiveNav.openDetail(context, (_) => const PlayHistoryPage()),
      ),
      _quickAction(
        context,
        Icons.library_music_outlined,
        '本地音乐',
        () => _switchTab('library'),
      ),
      _quickAction(
        context,
        Icons.favorite_border,
        '我的收藏',
        () => _switchTab('favorites'),
      ),
      _quickAction(
        context,
        Icons.queue_music,
        '歌单广场',
        () => _switchTab('playlists'),
      ),
      _quickAction(
        context,
        Icons.leaderboard_outlined,
        '排行榜',
        () => _switchTab('charts'),
      ),
      _quickAction(
        context,
        Icons.landscape,
        '场景音乐',
        () => _switchTab('scene'),
      ),
      _quickAction(
        context,
        Icons.search,
        '搜索',
        () => _switchTab('search'),
      ),
      if (hasRecognition)
        _quickAction(
          context,
          Icons.mic_none,
          '听歌识曲',
          () => _switchTab('recognition'),
        ),
    ];
    return GridView.count(
      crossAxisCount: 4,
      shrinkWrap: true,
      // 显式清零内边距：本页 extendBodyBehindAppBar=true，嵌套的 GridView 会把
      // 外部 MediaQuery 的安全区 padding 当作自身顶部内边距，导致网格整体下移、
      // 头像卡片下方出现大片空白。
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: AppSpacing.md,
      crossAxisSpacing: AppSpacing.xs,
      childAspectRatio: 0.92,
      children: actions,
    );
  }

  Widget _quickAction(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return InkResponse(
      onTap: onTap,
      radius: 44,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: cs.surfaceContainerHighest.withValues(alpha: 0.85),
            ),
            child: Icon(icon, color: cs.onSurfaceVariant),
          ),
          const Gap(AppSpacing.xs),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// 「我喜欢的音乐」卡片：与收藏 Tab 同一份数据。
  ///
  /// 版式参考图：方形爱心封面 + 名称/数量，右侧「心动模式」胶囊。
  Widget _buildLikedCard(BuildContext context, int count) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final netease = NeteaseAccountService.instance;
    final loggedIn = netease.isLoggedIn;
    final displayCount = loggedIn ? netease.likedCount : count;
    // 播放次数：仅登录且已拉到歌单列表时可用，取不到就不展示（不编造）。
    final likedPlaylist = loggedIn ? _likedNeteasePlaylist() : null;
    final playCount = likedPlaylist?.playCount ?? 0;
    final subtitle = playCount > 0
        ? '$displayCount 首歌曲 · ${_formatPlayCount(playCount)}次播放'
        : '$displayCount 首歌曲';
    final VoidCallback onOpen = loggedIn
        ? () => _openNeteaseLiked(context)
        : () => _switchTab('favorites');
    return Material(
      color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: AppRadius.mdAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.sm),
          child: Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [cs.primary, cs.tertiary],
                  ),
                ),
                child: Icon(Icons.favorite, color: cs.onPrimary),
              ),
              const Gap(AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '我喜欢的音乐',
                      style: tt.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Gap(2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              // 「心动模式」：以随机顺序播放喜欢的歌曲（网易云心动模式的最小实现）。
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => unawaited(_playLikedHeartMode()),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.favorite_border,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                      const Gap(4),
                      Text(
                        '心动模式',
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 「我喜欢的音乐」对应的网易云歌单（歌单列表未拉到时返回 null）。
  NeteasePlaylist? _likedNeteasePlaylist() {
    for (final p in _neteasePlaylists) {
      if (p.isLiked) return p;
    }
    return null;
  }

  /// 播放次数的亿/万缩写（与 MV 详情口径一致）。
  String _formatPlayCount(int count) {
    if (count >= 100000000) return '${(count / 100000000).toStringAsFixed(1)}亿';
    if (count >= 10000) return '${(count / 10000).toStringAsFixed(1)}万';
    return '$count';
  }

  /// 歌单区：文字 Tab（推荐歌单 / 最近播放 / 我的收藏）+ 计数标题 + 行列表。
  ///
  /// 版式参考图：Tab 为纯文字 + 选中下划线；标题行左侧「名称(数量)」，
  /// 右侧刷新/更多；歌曲行尾部常驻播放按钮。
  Widget _buildPlaylistSection(BuildContext context) {
    final neteaseLoggedIn = NeteaseAccountService.instance.isLoggedIn;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _playlistTabButton(context, 0, '我的歌单'),
            _playlistTabButton(context, 1, '最近播放'),
            if (neteaseLoggedIn) _playlistTabButton(context, 3, '每日推荐'),
            _playlistTabButton(context, 2, '推荐歌单'),
          ],
        ),
        const Gap(AppSpacing.xs),
        switch (_playlistTab) {
          0 => _buildMyPlaylistsTab(context),
          1 => _buildHistoryTab(context),
          3 => _buildDailyRecommendTab(context),
          _ => _buildRecommendTab(context),
        },
      ],
    );
  }

  Widget _playlistTabButton(BuildContext context, int index, String label) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final selected = _playlistTab == index;
    return Expanded(
      child: InkWell(
        borderRadius: AppRadius.mdAll,
        onTap: () => _selectPlaylistTab(index),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: tt.titleSmall?.copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? cs.onSurface : cs.onSurfaceVariant,
                ),
              ),
              const Gap(6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 3,
                width: selected ? 28 : 0,
                decoration: BoxDecoration(
                  color: cs.primary,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _selectPlaylistTab(int index) {
    if (_playlistTab == index) return;
    setState(() => _playlistTab = index);
    if (index == 0) {
      if (NeteaseAccountService.instance.isLoggedIn) {
        if (_neteasePlaylists.isEmpty) _loadNeteasePlaylists();
      } else if (_myPlaylists.isEmpty) {
        _loadMyPlaylists();
      }
    } else if (index == 1) {
      _loadRecent();
    } else if (index == 2) {
      final kugou = context.read<KugouProvider>();
      if (kugou.playlistList.isEmpty) kugou.getPlaylist();
    } else if (index == 3) {
      if (_dailyRecommendSongs.isEmpty) _loadDailyRecommend();
    }
  }

  /// Tab 0：我的歌单（账号歌单），内部下分 近期 / 创建 / 收藏。
  Widget _buildMyPlaylistsTab(BuildContext context) {
    if (NeteaseAccountService.instance.isLoggedIn) {
      return _buildNeteaseMyPlaylistsTab(context);
    }
    final created = _myPlaylists.where(_isCreatedByMe).toList();
    final collected = _myPlaylists.where((p) => !_isCreatedByMe(p)).toList();
    final recent = List<KugouPlaylistBrief>.from(_myPlaylists)
      ..sort((a, b) => _playlistAccessTime(b).compareTo(_playlistAccessTime(a)));

    final List<KugouPlaylistBrief> current;
    switch (_myPlaylistTab) {
      case 1:
        current = created;
        break;
      case 2:
        current = collected;
        break;
      default:
        current = recent;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _myPlaylistSubTab(context, 0, '近期', recent.length),
            const Gap(AppSpacing.lg),
            _myPlaylistSubTab(context, 1, '创建', created.length),
            const Gap(AppSpacing.lg),
            _myPlaylistSubTab(context, 2, '收藏', collected.length),
          ],
        ),
        const Gap(AppSpacing.xs),
        if (_myPlaylistsLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (current.isEmpty)
          _emptyHint(context, _myPlaylistEmptyHint)
        else
          for (final p in current) _playlistRow(context, p),
      ],
    );
  }

  String get _myPlaylistEmptyHint {
    switch (_myPlaylistTab) {
      case 1:
        return '还没有创建的歌单';
      case 2:
        return '还没有收藏的歌单';
      default:
        return '暂无歌单，登录账号后可同步';
    }
  }

  // ==================== 网易云账号：我的歌单 / 每日推荐 / 喜欢 ====================

  /// 网易云登录后 Tab 0：我的歌单（近期 / 创建 / 收藏）。
  Widget _buildNeteaseMyPlaylistsTab(BuildContext context) {
    final all = _neteasePlaylists.where((p) => !p.isLiked).toList();
    final created = all.where((p) => p.isCreated).toList();
    final collected = all.where((p) => !p.isCreated).toList();
    final recent = List<NeteasePlaylist>.from(all)
      ..sort((a, b) =>
          _neteaseAccessTime(b).compareTo(_neteaseAccessTime(a)));

    final List<NeteasePlaylist> current;
    switch (_myPlaylistTab) {
      case 1:
        current = created;
        break;
      case 2:
        current = collected;
        break;
      default:
        current = recent;
    }

    final String emptyHint;
    switch (_myPlaylistTab) {
      case 1:
        emptyHint = '还没有创建的歌单';
        break;
      case 2:
        emptyHint = '还没有收藏的歌单';
        break;
      default:
        emptyHint = '暂无歌单';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _myPlaylistSubTab(context, 0, '近期', recent.length),
            const Gap(AppSpacing.lg),
            _myPlaylistSubTab(context, 1, '创建', created.length),
            const Gap(AppSpacing.lg),
            _myPlaylistSubTab(context, 2, '收藏', collected.length),
          ],
        ),
        const Gap(AppSpacing.xs),
        // 有缓存列表时后台刷新不遮挡列表（仅首次无缓存才显示加载圈）。
        if (_neteasePlaylistsLoading && _neteasePlaylists.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (current.isEmpty)
          _emptyHint(context, emptyHint)
        else
          for (final p in current) _playlistRow(context, _neteaseToBrief(p)),
      ],
    );
  }

  int _neteaseAccessTime(NeteasePlaylist p) {
    final id = encodeLxPlaylistId(LxPlatform.netease, p.id);
    return _playlistAccessOrder[id] ?? 0;
  }

  KugouPlaylistBrief _neteaseToBrief(NeteasePlaylist p) {
    return KugouPlaylistBrief(
      id: encodeLxPlaylistId(LxPlatform.netease, p.id),
      name: p.name,
      coverUrl: p.coverUrl,
      songCount: p.songCount,
    );
  }

  Future<void> _loadNeteasePlaylists({bool force = false}) async {
    final svc = NeteaseAccountService.instance;
    if (!svc.isLoggedIn) {
      if (mounted) setState(() => _neteasePlaylists = const []);
      return;
    }
    if (_neteasePlaylistsLoading && !force) return;
    if (mounted) setState(() => _neteasePlaylistsLoading = true);
    // 秒开：先展示上次的本地缓存列表，随后再后台请求刷新。
    if (_neteasePlaylists.isEmpty) {
      final cached = await svc.loadCachedPlaylists();
      if (!mounted) return;
      if (cached.isNotEmpty && _neteasePlaylists.isEmpty) {
        setState(() => _neteasePlaylists = cached);
      }
    }
    try {
      final list = await svc.getUserPlaylists(force: force);
      if (!mounted) return;
      setState(() {
        _neteasePlaylists = list;
        _neteasePlaylistsLoading = false;
      });
    } catch (e) {
      debugPrint('[ScriptUserCenter] netease playlists failed: $e');
      if (!mounted) return;
      setState(() => _neteasePlaylistsLoading = false);
    }
  }

  Future<void> _loadDailyRecommend({bool force = false}) async {
    final svc = NeteaseAccountService.instance;
    if (!svc.isLoggedIn) {
      if (mounted) setState(() => _dailyRecommendSongs = const []);
      return;
    }
    if (_dailyRecommendLoading && !force) return;
    if (mounted) setState(() => _dailyRecommendLoading = true);
    try {
      final songs = await svc.getDailyRecommend();
      if (!mounted) return;
      setState(() {
        _dailyRecommendSongs = songs;
        _dailyRecommendLoading = false;
      });
    } catch (e) {
      debugPrint('[ScriptUserCenter] netease daily recommend failed: $e');
      if (!mounted) return;
      setState(() => _dailyRecommendLoading = false);
    }
  }

  Future<void> _openNeteaseLogin(BuildContext context) async {
    final ok = await showNeteaseLoginSheet(context);
    if (!mounted || !ok) return;
    unawaited(_loadNeteasePlaylists(force: true));
    unawaited(_loadDailyRecommend(force: true));
  }

  Future<void> _showNeteaseAccountSheet(BuildContext context) async {
    final netease = NeteaseAccountService.instance;
    final acc = netease.account;
    final nickname = (acc?.nickname ?? '').trim();
    final initial = nickname.isEmpty
        ? '云'
        : String.fromCharCode(nickname.runes.first);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scs = Theme.of(sheetContext).colorScheme;
        final stt = Theme.of(sheetContext).textTheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xs,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 账号信息卡：渐变底 + 头像 + 昵称 + UID
                Container(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.lgAll,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        scs.primaryContainer,
                        scs.primaryContainer.withValues(alpha: 0.5),
                      ],
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: scs.primary.withValues(alpha: 0.16),
                          border: Border.all(
                            color: scs.primary.withValues(alpha: 0.35),
                            width: 1.5,
                          ),
                        ),
                        child: Text(
                          initial,
                          style: stt.headlineSmall?.copyWith(
                            color: scs.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const Gap(AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    nickname.isEmpty ? '网易云用户' : nickname,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: stt.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: scs.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                                const Gap(AppSpacing.sm),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.sm,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: scs.primary.withValues(alpha: 0.18),
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.full,
                                    ),
                                  ),
                                  child: Text(
                                    '网易云',
                                    style: stt.labelSmall?.copyWith(
                                      color: scs.onPrimaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const Gap(AppSpacing.xxs),
                            Text(
                              'UID ${acc?.uid ?? '-'}',
                              style: stt.bodySmall?.copyWith(
                                color: scs.onPrimaryContainer
                                    .withValues(alpha: 0.75),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Gap(AppSpacing.sm),
                // 统计行：喜欢 / 歌单
                Row(
                  children: [
                    Expanded(
                      child: _accountStat(
                        sheetContext,
                        '喜欢',
                        '${netease.likedCount}',
                      ),
                    ),
                    Expanded(
                      child: _accountStat(
                        sheetContext,
                        '歌单',
                        '${_neteasePlaylists.length}',
                      ),
                    ),
                  ],
                ),
                const Gap(AppSpacing.md),
                // 退出账号：错误色浅底，突出危险操作
                Material(
                  color: scs.errorContainer.withValues(alpha: 0.55),
                  borderRadius: AppRadius.mdAll,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      await netease.logout();
                      showToast('已退出网易云账号');
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                        vertical: AppSpacing.md,
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.logout, size: 20, color: scs.error),
                          const Gap(AppSpacing.md),
                          Text(
                            '退出网易云账号',
                            style: stt.titleSmall?.copyWith(
                              color: scs.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 网易云账号弹窗里的一格统计。
  Widget _accountStat(BuildContext context, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: AppRadius.mdAll,
      ),
      child: Column(
        children: [
          Text(
            value,
            style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          const Gap(AppSpacing.xxs),
          Text(
            label,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// 「心动模式」：取喜欢的歌曲打乱顺序后整单起播（网易云心动模式的最小实现）。
  Future<void> _playLikedHeartMode() async {
    final List<Song> songs;
    if (NeteaseAccountService.instance.isLoggedIn) {
      songs = await NeteaseAccountService.instance.getLikedSongs();
    } else {
      songs = context.read<FavoritesProvider>().favorites;
    }
    if (!mounted) return;
    if (songs.isEmpty) {
      showToast('暂无喜欢的音乐', long: true);
      return;
    }
    final shuffled = List<Song>.of(songs)..shuffle();
    unawaited(context.read<PlayerProvider>().playOnlinePlaylist(shuffled, 0));
  }

  /// 打开「我喜欢的音乐」列表页（登录网易云时）。
  ///
  /// 优先用歌单列表里的真实歌单 id 构造 `lxpl:netease:<id>`（拿不到时退回 uid），
  /// 交给歌单详情页统一加载，用户即可浏览完整列表，而不是像「心动模式」那样直接起播。
  /// 歌单列表里带出的播放次数会一并传进详情页（拿不到为 0，详情页不展示）。
  void _openNeteaseLiked(BuildContext context) {
    final acc = NeteaseAccountService.instance.account;
    if (acc == null) return;
    String? cover;
    int playCount = 0;
    // 使用「我喜欢的音乐」的真实歌单 id（specialType==5，通常不等于 uid），
    // 走 v6 歌单详情即可拿到完整且与官方一致的收藏顺序；找不到再退回 uid。
    String likedId = '${acc.uid}';
    for (final p in _neteasePlaylists) {
      if (p.isLiked) {
        cover = p.coverUrl;
        likedId = p.id;
        playCount = p.playCount;
        break;
      }
    }
    final playlist = Playlist(
      id: encodeLxPlaylistId(LxPlatform.netease, likedId),
      name: '我喜欢的音乐',
      artworkUri: (cover != null && cover.trim().isNotEmpty) ? cover : null,
      songCount: NeteaseAccountService.instance.likedCount,
      // 歌单列表里拿到的播放次数直接带进详情页（拿不到为 0，详情页不展示）。
      playCount: playCount,
      songs: const [],
    );
    AdaptiveNav.openDetail(
      context,
      (_) => PlaylistPage(playlist: playlist, isInMyFavorites: true),
    );
  }

  /// 网易云登录后 Tab 3：每日推荐。
  Widget _buildDailyRecommendTab(BuildContext context) {
    final songs = _dailyRecommendSongs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(
          context,
          title: '每日推荐(${songs.length}首)',
          actions: [
            _headerIcon(
              Icons.refresh,
              '刷新每日推荐',
              () => _loadDailyRecommend(force: true),
            ),
          ],
        ),
        if (_dailyRecommendLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (songs.isEmpty)
          _emptyHint(context, '每日推荐获取失败或为空')
        else
          Column(
            children: [
              for (var i = 0; i < songs.length; i++)
                _songRow(context, songs[i], songs, i),
            ],
          ),
      ],
    );
  }

  /// 「我的歌单」子 Tab 按钮（纯文字 + 计数，选中加粗）。
  Widget _myPlaylistSubTab(
    BuildContext context,
    int index,
    String label,
    int count,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final selected = _myPlaylistTab == index;
    return InkWell(
      borderRadius: AppRadius.smAll,
      onTap: () {
        if (_myPlaylistTab == index) return;
        setState(() => _myPlaylistTab = index);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: tt.titleSmall?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? cs.onSurface : cs.onSurfaceVariant,
              ),
            ),
            if (count > 0) ...[
              const Gap(2),
              Text(
                '$count',
                style: tt.labelSmall?.copyWith(
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 账号歌单加载（创建 / 收藏）。未登录或离线时返回空列表。
  Future<void> _loadMyPlaylists({bool force = false}) async {
    if (_myPlaylistsLoading && !force) return;
    if (mounted) setState(() => _myPlaylistsLoading = true);
    try {
      final result = await KugouApiClient().getUserPlaylist(pagesize: 50);
      List<dynamic>? list;
      final data = result?['data'];
      if (data is List) {
        list = data;
      } else if (data is Map<String, dynamic>) {
        list = data['info'] as List<dynamic>?;
        list ??= data['list'] as List<dynamic>?;
      }
      final parsed = <KugouPlaylistBrief>[];
      for (final e in list ?? const []) {
        if (e is! Map<String, dynamic>) continue;
        final type = int.tryParse('${e['type']}') ?? 0;
        final source = int.tryParse('${e['source']}') ?? 0;
        if (type == 1 && source == 2) continue; // 跳过收藏的专辑
        parsed.add(KugouPlaylistBrief.fromJson(e));
      }
      if (!mounted) return;
      setState(() {
        _myPlaylists = parsed;
        _myPlaylistsLoading = false;
      });
    } catch (e) {
      debugPrint('[MyPlaylists] 加载失败: $e');
      if (mounted) setState(() => _myPlaylistsLoading = false);
    }
  }

  String? get _currentUserId => KugouApiClient().userid;

  bool _isCreatedByMe(KugouPlaylistBrief p) {
    final uid = _currentUserId;
    if (uid == null) return false;
    if (p.listCreateUserid != null && p.listCreateUserid!.isNotEmpty) {
      return p.listCreateUserid == uid;
    }
    if (p.type == 0 && p.source != 2) return true;
    if (p.name == '我喜欢' || p.name == '默认收藏') return true;
    if (p.type == 1 || p.source == 2) return false;
    return false;
  }

  int _playlistAccessTime(KugouPlaylistBrief p) =>
      _playlistAccessOrder[p.globalCollectionId ?? p.id] ?? 0;

  Future<void> _loadPlaylistAccessOrder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('playlist_access_order');
      if (raw == null || raw.isEmpty) return;
      final map = <String, int>{};
      for (final part in raw.split(',')) {
        final kv = part.split(':');
        if (kv.length == 2) {
          final ts = int.tryParse(kv[1]);
          if (ts != null) map[kv[0]] = ts;
        }
      }
      if (!mounted) return;
      setState(() {
        _playlistAccessOrder
          ..clear()
          ..addAll(map);
      });
    } catch (_) {}
  }

  /// 记录歌单访问时间戳，供「近期」排序。
  Future<void> _recordPlaylistAccess(KugouPlaylistBrief playlist) async {
    final key = playlist.globalCollectionId ?? playlist.id;
    _playlistAccessOrder[key] = DateTime.now().millisecondsSinceEpoch;
    if (mounted) setState(() {});
    try {
      final prefs = await SharedPreferences.getInstance();
      final parts = _playlistAccessOrder.entries
          .map((e) => '${e.key}:${e.value}')
          .join(',');
      await prefs.setString('playlist_access_order', parts);
    } catch (_) {}
  }

  /// Tab 2：平台推荐歌单（与「歌单」Tab 同源）。
  Widget _buildRecommendTab(BuildContext context) {
    return Selector<KugouProvider, List<KugouPlaylistBrief>>(
      selector: (_, kugou) => kugou.playlistList,
      builder: (context, playlists, _) {
        final items = playlists.take(6).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHeader(
              context,
              title: '推荐歌单(${playlists.length}个)',
              actions: [
                _headerIcon(
                  Icons.refresh,
                  '刷新歌单',
                  () => context.read<KugouProvider>().getPlaylist(),
                ),
                _headerIcon(
                  Icons.more_horiz,
                  '全部歌单',
                  () => _switchTab('playlists'),
                ),
              ],
            ),
            if (items.isEmpty)
              _emptyHint(context, '暂无推荐歌单')
            else
              for (final p in items) _playlistRow(context, p),
          ],
        );
      },
    );
  }

  /// Tab 1：最近播放（换源模式读本机历史，不依赖登录）。
  Widget _buildHistoryTab(BuildContext context) {
    final songs = _recentSongs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader(
          context,
          title: '最近播放(${songs.length}首)',
          actions: [
            _headerIcon(
              Icons.refresh,
              '刷新记录',
              () => _loadRecent(force: true),
            ),
            _headerIcon(
              Icons.more_horiz,
              '播放历史',
              () => AdaptiveNav.openDetail(
                context,
                (_) => const PlayHistoryPage(),
              ),
            ),
          ],
        ),
        if (_recentLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (songs.isEmpty)
          _emptyHint(context, '还没有播放记录')
        else
          Column(
            children: [
              for (var i = 0; i < songs.length; i++)
                _songRow(context, songs[i], songs, i),
            ],
          ),
      ],
    );
  }

  /// 标题行：左侧计数标题，右侧操作按钮。
  Widget _sectionHeader(
    BuildContext context, {
    required String title,
    List<Widget> actions = const [],
  }) {
    final tt = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        ...actions,
      ],
    );
  }

  Widget _headerIcon(IconData icon, String tooltip, VoidCallback onTap) {
    return IconButton(
      icon: Icon(icon, size: 20),
      tooltip: tooltip,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    );
  }

  Widget _emptyHint(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: Text(
          text,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  /// 歌曲行：复用统一的 [SongListItem]（网易云风格：封面｜歌名/歌手-专辑｜
  /// 时长｜收藏｜更多）。收藏走 FavoritesProvider（网易云歌曲真写入），
  /// 「更多」即歌曲详情菜单。
  Widget _songRow(
    BuildContext context,
    Song song,
    List<Song> queue,
    int index,
  ) {
    return SongListItem(
      song: song,
      trailingActions: SongTrailingActions.full,
      onTap: () => unawaited(
        context.read<PlayerProvider>().playOnlinePlaylist(queue, index),
      ),
    );
  }

  /// 播放推荐歌单：先按歌单详情同一套加载器取歌，再整单起播。
  Future<void> _playPlaylistBrief(
    BuildContext context,
    KugouPlaylistBrief brief,
  ) async {
    if (_playingPlaylistIds.contains(brief.id)) return;
    setState(() => _playingPlaylistIds.add(brief.id));
    try {
      final result = await PlaylistSongsLoader.fetch(
        context,
        brief.toPlaylist(),
        isInMyFavorites: false,
      );
      if (!mounted) return;
      if (result.songs.isEmpty) {
        showToast('歌单加载失败或为空', long: true);
        return;
      }
      unawaited(
        context.read<PlayerProvider>().playOnlinePlaylist(result.songs, 0),
      );
    } finally {
      if (mounted) setState(() => _playingPlaylistIds.remove(brief.id));
    }
  }

  Widget _playlistRow(
    BuildContext context,
    KugouPlaylistBrief playlist,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final loading = _playingPlaylistIds.contains(playlist.id);
    // 封面地址可能为空串（部分平台歌单无封面），统一按空白判空回退占位。
    final cover = playlist.coverUrl?.trim() ?? '';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: AppRadius.mdAll,
        onTap: () {
          unawaited(_recordPlaylistAccess(playlist));
          AdaptiveNav.openDetail(
            context,
            (_) => PlaylistPage(playlist: playlist.toPlaylist()),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: AppRadius.smAll,
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: cover.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: cover,
                          fit: BoxFit.cover,
                          memCacheWidth: 156,
                          memCacheHeight: 156,
                          errorWidget: (_, _, _) => _coverPlaceholder(cs),
                        )
                      : _coverPlaceholder(cs),
                ),
              ),
              const Gap(AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (playlist.songCount > 0) ...[
                      const Gap(2),
                      Text(
                        '${playlist.songCount} 首',
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (loading)
                const Padding(
                  padding: EdgeInsets.all(6),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  tooltip: '播放歌单',
                  onPressed: () => _playPlaylistBrief(context, playlist),
                  icon: Icon(
                    Icons.play_circle_outline,
                    size: 28,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              Icon(
                Icons.chevron_right,
                color: cs.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _coverPlaceholder(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerHighest,
      child: Icon(Icons.queue_music, color: cs.onSurfaceVariant, size: 24),
    );
  }

  /// 左上角菜单：网易云风格左侧栏（磨砂半透明 + 用户信息头部 + 分组菜单）。
  ///
  /// 取代原先的底部弹层：入口仍收着音源管理、设置与播放模式切换。
  Widget _buildDrawer(BuildContext context, ScriptManifest? active) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final subtitle = active == null
        ? '尚未启用脚本音源'
        : '${active.name} · 最高 ${active.maxQuality.label}';
    return Drawer(
      width: 316,
      backgroundColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      child: ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: ColoredBox(
            color: cs.surface.withValues(alpha: 0.86),
            child: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 头部：头像 + 名称 + 音源信息（对齐图 1 的用户信息区）
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.lg,
                      AppSpacing.sm,
                      AppSpacing.md,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 52,
                          height: 52,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [cs.primary, cs.tertiary],
                            ),
                          ),
                          child: Icon(
                            Icons.graphic_eq_rounded,
                            size: 26,
                            color: cs.onPrimary,
                          ),
                        ),
                        const Gap(AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '我的音乐',
                                style: tt.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.2,
                                ),
                              ),
                              const Gap(AppSpacing.xxs),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: cs.outlineVariant),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.md,
                      ),
                      children: [
                        _drawerItem(
                          context,
                          icon: Icons.swap_horiz,
                          title: '音源管理',
                          subtitle: '导入 / 测试 / 删除脚本',
                          onTap: () => _openFromDrawer(
                            context,
                            const SourceSettingsPage(),
                          ),
                        ),
                        _drawerItem(
                          context,
                          icon: Icons.settings_outlined,
                          title: '设置',
                          subtitle: '播放、音质、外观与实验室功能',
                          onTap: () =>
                              _openFromDrawer(context, const SettingsPage()),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.lg,
                            AppSpacing.sm,
                            AppSpacing.lg,
                            AppSpacing.sm,
                          ),
                          child: Divider(
                            height: 1,
                            color: cs.outlineVariant,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest
                                .withValues(alpha: 0.5),
                            borderRadius: AppRadius.lgAll,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.play_circle_outline,
                                    size: 16,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  const Gap(AppSpacing.xs),
                                  Text(
                                    '播放模式',
                                    style: tt.labelLarge?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              const Gap(AppSpacing.md),
                              Consumer<SourceModeProvider>(
                                builder: (_, provider, _) =>
                                    SegmentedButton<SourceMode>(
                                      showSelectedIcon: false,
                                      segments: const [
                                        ButtonSegment(
                                          value: SourceMode.kugou,
                                          label: Text('酷狗'),
                                        ),
                                        ButtonSegment(
                                          value: SourceMode.script,
                                          label: Text('换源'),
                                        ),
                                      ],
                                      selected: {provider.mode},
                                      onSelectionChanged: (selection) {
                                        Navigator.of(context).pop();
                                        provider.setMode(selection.first);
                                      },
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _drawerItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: cs.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: AppRadius.lgAll,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.md,
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.14),
                    borderRadius: AppRadius.mdAll,
                  ),
                  child: Icon(icon, size: 22, color: cs.primary),
                ),
                const Gap(AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: tt.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Gap(AppSpacing.xxs),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 从侧栏打开页面：先关抽屉，再 push 到当前页面的导航栈（返回回到「我的」）。
  ///
  /// 抽屉是所在路由的 LocalHistoryEntry，必须用「最近的」Navigator 关闭；
  /// 之前用 rootNavigator.pop()，实际把承载「我的」的整条页面路由弹掉了，
  /// 于是从设置/音源管理手势返回时没有可回退的页面，直接退到系统桌面。
  void _openFromDrawer(BuildContext context, Widget page) {
    Navigator.of(context).pop();
    AdaptiveNav.openDetail(context, (_) => page);
  }

  /// 快捷入口切页：一律以二级页打开（返回回到「我的」）。
  void _switchTab(String tabId) => shortcutPageRequest.value = tabId;
}
