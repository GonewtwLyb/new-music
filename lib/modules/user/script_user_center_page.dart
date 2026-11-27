import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/layout/adaptive_navigator.dart';
import '../../core/source/source_mode_provider.dart';
import '../../core/source/source_manager.dart';
import '../../core/theme/app_dimens.dart';
import '../../main.dart' show handleShortcut;
import '../../providers/favorites_provider.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/tab_config_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../sources/script/script_models.dart';
import '../launchpad/launchpad_page.dart';
import '../playlist/playlist_page.dart';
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
  @override
  void initState() {
    super.initState();
    // 歌单列表与搜索/歌单页共用 Provider 缓存，缺失时补拉一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final kugou = context.read<KugouProvider>();
      if (kugou.playlistList.isEmpty) kugou.getPlaylist();
    });
  }

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<SourceManager>();
    final active = manager.activeScript;
    final mode = context.watch<SourceModeProvider>().mode;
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
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.menu),
          tooltip: '设置与音源管理',
          onPressed: () => _openMoreMenu(context),
        ),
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
              _buildHeader(context, active, mode),
              const Gap(AppSpacing.lg),
              _buildStats(context, localCount, favoriteCount, playlistCount),
              const Gap(AppSpacing.lg),
              _buildQuickActions(context),
              const Gap(AppSpacing.lg),
              _buildLikedCard(context, favoriteCount),
              const Gap(AppSpacing.lg),
              _buildPlaylistSection(context),
            ],
          ),
        ],
      ),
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

  /// 头部：头像 + 名称 + 模式标签 + 音源信息。
  Widget _buildHeader(
    BuildContext context,
    ScriptManifest? active,
    SourceMode mode,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final modeLabel = mode == SourceMode.script ? '换源模式' : '酷狗模式';
    final subtitle = active == null
        ? '尚未启用脚本音源 · 点此切换'
        : '${active.name} · 最高 ${active.maxQuality.label}';
    return Column(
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
            radius: 42,
            backgroundColor: cs.primaryContainer,
            child: Icon(
              Icons.headphones,
              size: 42,
              color: cs.onPrimaryContainer,
            ),
          ),
        ),
        const Gap(AppSpacing.md),
        Text(
          '我的音乐',
          style: tt.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const Gap(AppSpacing.xs),
        Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        const Gap(AppSpacing.sm),
        // 模式标签：点一下就能切换（音源管理里的同一入口）
        ActionChip(
          avatar: const Icon(Icons.swap_horiz, size: 16),
          label: Text(modeLabel),
          onPressed: () => _openMoreMenu(context),
        ),
      ],
    );
  }

  /// 数据行：本地歌曲 / 收藏 / 歌单，对应三个主 Tab 的规模。
  Widget _buildStats(
    BuildContext context,
    int localCount,
    int favoriteCount,
    int playlistCount,
  ) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _stat(context, '$localCount', '本地歌曲'),
        _stat(context, '$favoriteCount', '我的收藏'),
        _stat(context, '$playlistCount', '平台歌单'),
      ],
    );
  }

  Widget _stat(BuildContext context, String value, String label) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      children: [
        Text(
          value,
          style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        const Gap(AppSpacing.xxs),
        Text(
          label,
          style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
        ),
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
  Widget _buildLikedCard(BuildContext context, int count) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      borderRadius: AppRadius.lgAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _switchTab('favorites'),
        child: Ink(
          height: 76,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [cs.primary, cs.tertiary],
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.onPrimary.withValues(alpha: 0.18),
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
                        color: cs.onPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Gap(2),
                    Text(
                      '$count 首',
                      style: tt.bodySmall?.copyWith(
                        color: cs.onPrimary.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: cs.onPrimary.withValues(alpha: 0.8),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 平台歌单：与「歌单」Tab 同源，展示前几个并提供「更多」。
  Widget _buildPlaylistSection(BuildContext context) {
    return Selector<KugouProvider, List<KugouPlaylistBrief>>(
      selector: (_, kugou) => kugou.playlistList,
      builder: (context, playlists, _) {
        if (playlists.isEmpty) return const SizedBox.shrink();
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        final items = playlists.take(4).toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '推荐歌单',
                  style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => _switchTab('playlists'),
                  child: const Text('更多'),
                ),
              ],
            ),
            const Gap(AppSpacing.xs),
            for (final p in items)
              _playlistRow(context, p, cs, tt),
          ],
        );
      },
    );
  }

  Widget _playlistRow(
    BuildContext context,
    KugouPlaylistBrief playlist,
    ColorScheme cs,
    TextTheme tt,
  ) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: AppRadius.mdAll,
        onTap: () => AdaptiveNav.openDetail(
          context,
          (_) => PlaylistPage(playlist: playlist.toPlaylist()),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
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

  /// 左上角菜单：音源管理、设置与播放模式切换都收在这里。
  void _openMoreMenu(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.swap_horiz),
              title: const Text('音源管理'),
              subtitle: const Text('导入 / 测试 / 删除脚本'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(builder: (_) => const SourceSettingsPage()),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.settings),
              title: const Text('设置'),
              subtitle: const Text('播放、音质、外观与实验室功能'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(builder: (_) => const SettingsPage()),
                );
              },
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.lg,
                AppSpacing.md,
              ),
              child: Consumer<SourceModeProvider>(
                builder: (_, provider, _) => Row(
                  children: [
                    Expanded(
                      child: Text(
                        '播放模式',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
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
                        Navigator.of(sheetContext).pop();
                        provider.setMode(selection.first);
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
        ),
      ),
    );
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
            handleShortcut('action_open_$id');
          },
          onTabUnpinned: (id) => tabConfig.toggleTabVisibility(id),
        ),
      ),
    );
  }

  /// 先退出 LaunchPad，再交给主页壳层解析目标 tab：
  /// 已可见 → 切主 tab；被隐藏 → 以二级页打开。
  void _openTabFromLaunchPad(BuildContext context, String tabId) {
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
    handleShortcut('action_open_$tabId');
  }

  /// 快捷入口切页：交给主页壳层解析（可见 → 切 Tab，隐藏 → 二级页）。
  void _switchTab(String tabId) => handleShortcut('action_open_$tabId');
}
