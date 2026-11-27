import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/layout/adaptive_navigator.dart';
import '../../core/source/source_mode_provider.dart';
import '../../core/source/source_manager.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_toast.dart';
import '../../data/models/song.dart';
import '../../data/repositories/history_repository.dart';
import '../../main.dart' show shortcutPageRequest;
import '../../providers/favorites_provider.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/tab_config_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../sources/script/script_models.dart';
import '../launchpad/launchpad_page.dart';
import '../playlist/playlist_page.dart';
import '../playlist/playlist_songs_loader.dart';
import '../settings/settings_page.dart';
import '../source_manager/source_settings_page.dart';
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

  /// 歌单区当前 Tab：0 = 推荐歌单，1 = 最近播放，2 = 我的收藏。
  int _playlistTab = 0;

  /// 最近播放（换源模式读本机 `HistoryRepository`，与播放历史页「在线」同源）。
  List<Song> _recentSongs = const [];
  bool _recentLoading = false;

  /// 正在拉取歌曲准备起播的歌单 id（行尾按钮换成转圈）。
  final Set<String> _playingPlaylistIds = <String>{};

  @override
  void initState() {
    super.initState();
    // 歌单列表与搜索/歌单页共用 Provider 缓存，缺失时补拉一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final kugou = context.read<KugouProvider>();
      if (kugou.playlistList.isEmpty) kugou.getPlaylist();
      _loadRecent();
    });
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
              ),
              const Gap(AppSpacing.lg),
              _buildQuickActions(context),
              const Gap(AppSpacing.xs),
              _buildMusicAppsRow(context),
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
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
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
            child: CircleAvatar(
              radius: 40,
              backgroundColor: cs.primaryContainer,
              child: Icon(
                Icons.headphones,
                size: 40,
                color: cs.onPrimaryContainer,
              ),
            ),
          ),
          const Gap(AppSpacing.sm),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '我的音乐',
                style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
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
                  active == null ? '未连接' : active.maxQuality.label,
                  style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            ],
          ),
          const Gap(AppSpacing.md),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _inlineStat(context, '$localCount', '本地'),
              const Gap(AppSpacing.lg),
              _inlineStat(context, '$favoriteCount', '收藏'),
              const Gap(AppSpacing.lg),
              _inlineStat(context, '$playlistCount', '歌单'),
            ],
          ),
        ],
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
        const Gap(4),
        Text(
          label,
          style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }

  /// 「+ 音乐应用」行：进入音源管理（脚本音源即本 App 的「音乐应用」）。
  Widget _buildMusicAppsRow(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: AppRadius.mdAll,
      onTap: () =>
          AdaptiveNav.openDetail(context, (_) => const SourceSettingsPage()),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.add, size: 18, color: cs.onSurfaceVariant),
            const Gap(4),
            Text(
              '音乐应用',
              style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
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
        Icons.grid_view,
        'LaunchPad',
        () => _openLaunchPad(context),
      ),
      _quickAction(
        context,
        Icons.leaderboard_outlined,
        '排行榜',
        () => _switchTab('charts'),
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
  /// 版式参考图：方形爱心封面 + 名称/数量，右侧「播放全部」胶囊。
  Widget _buildLikedCard(BuildContext context, int count) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: AppRadius.mdAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _switchTab('favorites'),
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
                      '$count 首歌曲',
                      style: tt.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: _playFavorites,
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
                        '播放全部',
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

  /// 歌单区：文字 Tab（推荐歌单 / 最近播放 / 我的收藏）+ 计数标题 + 行列表。
  ///
  /// 版式参考图：Tab 为纯文字 + 选中下划线；标题行左侧「名称(数量)」，
  /// 右侧刷新/更多；歌曲行尾部常驻播放按钮。
  Widget _buildPlaylistSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            _playlistTabButton(context, 0, '推荐歌单'),
            _playlistTabButton(context, 1, '最近播放'),
            _playlistTabButton(context, 2, '我的收藏'),
          ],
        ),
        const Gap(AppSpacing.xs),
        switch (_playlistTab) {
          0 => _buildRecommendTab(context),
          1 => _buildHistoryTab(context),
          _ => _buildFavoritesTab(context),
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
      final kugou = context.read<KugouProvider>();
      if (kugou.playlistList.isEmpty) kugou.getPlaylist();
    } else if (index == 1) {
      _loadRecent();
    }
  }

  /// Tab 1：平台推荐歌单（与「歌单」Tab 同源）。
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

  /// Tab 2：最近播放（换源模式读本机历史，不依赖登录）。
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
          Selector<PlayerProvider, (String?, bool)>(
            selector: (_, p) => (p.currentSong?.id, p.isPlaying),
            builder: (context, playerState, _) => Column(
              children: [
                for (var i = 0; i < songs.length; i++)
                  _songRow(context, songs[i], songs, i, playerState),
              ],
            ),
          ),
      ],
    );
  }

  /// Tab 3：我的收藏（与「我喜欢的音乐」同源）。
  Widget _buildFavoritesTab(BuildContext context) {
    return Selector<FavoritesProvider, int>(
      selector: (_, p) => p.favorites.length,
      builder: (context, count, _) {
        final songs = context
            .read<FavoritesProvider>()
            .favorites
            .take(8)
            .toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionHeader(
              context,
              title: '我的收藏($count首)',
              actions: [
                _headerIcon(
                  Icons.more_horiz,
                  '全部收藏',
                  () => _switchTab('favorites'),
                ),
              ],
            ),
            if (songs.isEmpty)
              _emptyHint(context, '还没有收藏歌曲')
            else
              Selector<PlayerProvider, (String?, bool)>(
                selector: (_, p) => (p.currentSong?.id, p.isPlaying),
                builder: (context, playerState, _) => Column(
                  children: [
                    for (var i = 0; i < songs.length; i++)
                      _songRow(context, songs[i], songs, i, playerState),
                  ],
                ),
              ),
          ],
        );
      },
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

  /// 歌曲行：封面 + 歌名/歌手 + 播放按钮（当前曲显示暂停）。
  Widget _songRow(
    BuildContext context,
    Song song,
    List<Song> queue,
    int index,
    (String?, bool) playerState,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final isCurrent = playerState.$1 == song.id;
    final isPlaying = isCurrent && playerState.$2;
    final artwork = song.artworkUri;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: AppRadius.mdAll,
        onTap: () => unawaited(
          context.read<PlayerProvider>().playOnlinePlaylist(queue, index),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: artwork != null && artwork.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: artwork,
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
                      song.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: isCurrent ? cs.primary : null,
                      ),
                    ),
                    const Gap(2),
                    Text(
                      isUnknownArtist(song.artist) ? '未知歌手' : song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: isPlaying ? '暂停' : '播放',
                onPressed: () {
                  final player = context.read<PlayerProvider>();
                  if (isCurrent) {
                    unawaited(isPlaying ? player.pause() : player.resume());
                  } else {
                    unawaited(player.playOnlinePlaylist(queue, index));
                  }
                },
                icon: Icon(
                  isPlaying
                      ? Icons.pause_circle_filled
                      : Icons.play_circle_outline,
                  size: 28,
                  color: isCurrent ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 播放「我喜欢的音乐」全部歌曲（换源歌曲走脚本取链）。
  void _playFavorites() {
    final favorites = context.read<FavoritesProvider>().favorites;
    if (favorites.isEmpty) {
      showToast('还没有收藏歌曲', long: true);
      return;
    }
    unawaited(context.read<PlayerProvider>().playOnlinePlaylist(favorites, 0));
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
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: AppRadius.mdAll,
        onTap: () => AdaptiveNav.openDetail(
          context,
          (_) => PlaylistPage(playlist: playlist.toPlaylist()),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: AppRadius.smAll,
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: playlist.coverUrl != null
                      ? CachedNetworkImage(
                          imageUrl: playlist.coverUrl!,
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
      width: 304,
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
                        CircleAvatar(
                          radius: 26,
                          backgroundColor: cs.primaryContainer,
                          child: Icon(
                            Icons.headphones,
                            size: 26,
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                        const Gap(AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '我的音乐',
                                style: tt.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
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
                        vertical: AppSpacing.sm,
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
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.lg,
                            0,
                            AppSpacing.lg,
                            AppSpacing.md,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                '播放模式',
                                style: tt.labelMedium?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              const Gap(AppSpacing.sm),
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
    return ListTile(
      leading: Icon(icon, color: cs.onSurface),
      title: Text(title),
      subtitle: Text(subtitle),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.xxs,
      ),
      onTap: onTap,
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

  /// 「我的」里的 LaunchPad 入口：作为二级路由打开，点击卡片后回退并切到目标页。
  void _openLaunchPad(BuildContext context) {
    final tabConfig = context.read<TabConfigProvider>();
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (routeContext) => LaunchPadPage(
          asRoute: true,
          onTabSelected: (id) => _openTabFromLaunchPad(routeContext, id),
          onTabOpened: (id) => _openTabFromLaunchPad(routeContext, id),
          onTabEnabled: (id) async {
            final navigator = Navigator.of(routeContext);
            await tabConfig.toggleTabVisibility(id);
            if (!routeContext.mounted) return;
            if (navigator.canPop()) navigator.pop();
            shortcutPageRequest.value = id;
          },
          onTabUnpinned: (id) => tabConfig.toggleTabVisibility(id),
        ),
      ),
    );
  }

  /// 先退出 LaunchPad，再以二级页打开目标 tab：
  /// 手势/系统返回回到「我的」，不会停在目标 Tab。
  void _openTabFromLaunchPad(BuildContext context, String tabId) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
    shortcutPageRequest.value = tabId;
  }

  /// 快捷入口切页：一律以二级页打开（返回回到「我的」）。
  void _switchTab(String tabId) => shortcutPageRequest.value = tabId;
}
