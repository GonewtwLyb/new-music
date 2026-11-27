import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:provider/provider.dart';

import '../../core/layout/adaptive_navigator.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/remote/tv_scroll_region.dart';
import '../../core/theme/app_dimens.dart';
import '../../providers/kugou_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/app_empty_state.dart';
import '../../widgets/lx_platform_bar.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import '../../widgets/pinchable_grid_view.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import 'playlist_page.dart';

/// 歌单广场（换源模式专属 Tab）。
///
/// 与搜索页的「推荐歌单」区块互不影响：这里展示落雪内置平台（kw/tx/wy/mg）
/// 的完整歌单目录，点卡片进入现有 [PlaylistPage]。
class PlaylistSquarePage extends StatefulWidget {
  const PlaylistSquarePage({super.key});

  @override
  State<PlaylistSquarePage> createState() => _PlaylistSquarePageState();
}

class _PlaylistSquarePageState extends State<PlaylistSquarePage> {
  /// 与 [ScrollAwareAppBar] 共享的滚动控制器
  final ScrollController _scrollController = ScrollController();
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    // 已有缓存时先渲染，避免进入页面先白屏再闪一下。
    _isLoading = context.read<KugouProvider>().playlistList.isEmpty;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await context.read<KugouProvider>().getPlaylist();
      if (mounted) setState(() => _isLoading = false);
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: ScrollAwareAppBar(
        title: '歌单',
        opaque: true,
        scrollController: _scrollController,
      ),
      body: Column(
        children: [
          // 换源模式：歌单由落雪内置平台提供，切换平台后 Provider 自行重拉。
          const LxPlatformBar(),
          Expanded(
            child: _isLoading
                ? const Center(child: M3ELoadingIndicator())
                : _buildGrid(context),
          ),
        ],
      ),
    );
  }

  Widget _buildGrid(BuildContext context) {
    return Selector<KugouProvider, List<KugouPlaylistBrief>>(
      selector: (_, kugou) => kugou.playlistList,
      builder: (context, playlists, _) {
        if (playlists.isEmpty) {
          return AppEmptyState(
            icon: Icons.queue_music,
            title: '暂无歌单',
            action: FilledButton.tonal(
              onPressed: () => context.read<KugouProvider>().getPlaylist(
                forceRefresh: true,
              ),
              child: const Text('重试'),
            ),
          );
        }
        return Md3PullToRefresh(
          onRefresh: () =>
              context.read<KugouProvider>().getPlaylist(forceRefresh: true),
          child: TvScrollRegion(
            memoryKey: 'tv/playlist-square',
            horizontalEdge: DpadEdgeBehavior.leave,
            child: PinchableGridView(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              spacing: 12.0,
              childAspectRatio: 0.78,
              itemCount: playlists.length,
              itemBuilder: (context, i) {
                final playlist = playlists[i];
                return _PlaylistGridCard(
                  name: playlist.name,
                  coverUrl: playlist.coverUrl,
                  songCount: playlist.songCount,
                  onTap: () => AdaptiveNav.openDetail(
                    context,
                    (_) => PlaylistPage(playlist: playlist.toPlaylist()),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// 歌单网格卡片：封面 + 标题 + 歌曲数。
class _PlaylistGridCard extends StatelessWidget {
  final String name;
  final String? coverUrl;
  final int songCount;
  final VoidCallback? onTap;

  const _PlaylistGridCard({
    required this.name,
    this.coverUrl,
    this.songCount = 0,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final card = ClipRRect(
      borderRadius: AppRadius.mdAll,
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: cs.surfaceContainerLow,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: coverUrl != null
                    ? CachedNetworkImage(
                        imageUrl: coverUrl!,
                        memCacheWidth: 540,
                        memCacheHeight: 540,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        placeholder: (_, _) => _placeholder(cs),
                        errorWidget: (_, _, _) => _placeholder(cs),
                      )
                    : _placeholder(cs),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.md,
                  AppSpacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                    ),
                    if (songCount > 0) ...[
                      const Gap(AppSpacing.xxs),
                      Text(
                        '$songCount 首',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            Theme.of(context).textTheme.labelSmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // tv: 网格卡片单停点（OK = 进入歌单详情）。
    return TvCardFocus(
      onSelect: onTap,
      debugLabel: 'playlist-square-card',
      child: card,
    );
  }

  Widget _placeholder(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.queue_music, color: cs.onSurfaceVariant, size: 32),
      ),
    );
  }
}
