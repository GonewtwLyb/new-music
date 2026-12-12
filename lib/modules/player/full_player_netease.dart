// 网易云音乐风格播放页。
//
// 布局对齐网易云「黑胶唱片」播放页：
//   * 主视图：模糊封面背景 + 黑胶唱片（播放时旋转）+ 唱针（暂停抬起 / 播放落下），
//     点按唱片切到歌词页；
//   * 歌词页：居中大字歌词（当前行加粗高亮，点行跳转播放位置），点空白处回到唱片；
//   * 底部 chrome：喜欢 / 评论 / 定时关闭 / 更多 → 进度条（含时间）→
//     循环模式 · 上一曲 · 播放暂停 · 下一曲 · 播放列表；
//   * 顶栏：下箭头收起、歌名与歌手、右侧更多。
//
// 歌词管线与 car_mode_lyric_bar.dart 同源：本地内嵌歌词 → KugouProvider
// （在线/按歌名搜索兜底）→ parseLyricOffMainThread 解析成 LyricLine，
// positionNotifier（~200ms）驱动行定位与滚动。

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/desktop_lyric_service.dart'
    show parseLyricOffMainThread;
import '../../core/utils/local_lyric_loader.dart';
import '../../core/source/song_identity.dart';
import '../../data/models/song.dart';
import '../../data/repositories/song_match_repository.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/local_favorites_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/song_match_provider.dart';
import '../../services/netease/netease_account_service.dart';
import '../user/netease_login_sheet.dart';
import '../../widgets/apple_lyrics/models/lyric_line.dart';
import '../../widgets/apple_lyrics/utils/lyric_credit_filter.dart';
import '../../widgets/player_artwork_image.dart';
import '../../widgets/player_playlist_view.dart';
import '../../widgets/player_seek_bar.dart';
import 'comments_view.dart';
import 'player_cover_morph_layer.dart';
import 'playback_center_sheet.dart';
import 'sleep_timer_sheet.dart';
import 'song_info_page.dart';
import 'speed_picker_sheet.dart';

class NeteaseStyleFullPlayer extends StatefulWidget {
  const NeteaseStyleFullPlayer({super.key});

  @override
  State<NeteaseStyleFullPlayer> createState() => _NeteaseStyleFullPlayerState();
}

class _NeteaseStyleFullPlayerState extends State<NeteaseStyleFullPlayer>
    with TickerProviderStateMixin {
  /// 黑胶唱片旋转（24s 一圈）。播放中重复，暂停即停。
  late final AnimationController _discSpin;

  /// 唱针落下/抬起（0 = 抬起，1 = 贴住唱片）。
  late final AnimationController _tonearm;

  /// 当前是否展示歌词页。
  bool _showLyrics = false;

  /// 歌词滚动控制器。
  final ScrollController _lyricScroll = ScrollController();

  /// 播放列表面板滚动锚点（多次打开保持位置，由本页负责释放）。
  final PlaylistScrollAnchor _queueAnchor = PlaylistScrollAnchor();

  /// 已解析（且经作者信息过滤）的歌词行。
  List<LyricLine> _lines = const [];

  /// 本次歌词请求的令牌与已加载歌曲键，用于丢弃迟到结果 / 判重。
  int _fetchToken = 0;
  String _loadedLyricKey = '';
  bool _isLoadingLyrics = false;

  /// 已自动滚动到的行下标。
  int _lyricScrollIndex = -1;

  /// 拖动进度条前是否在播放（松手后恢复）。
  bool _wasPlayingBeforeSeek = false;

  PlayerProvider? _boundPlayer;

  @override
  void initState() {
    super.initState();
    _discSpin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 24),
    );
    _tonearm = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final player = context.read<PlayerProvider>();
    if (!identical(player, _boundPlayer)) {
      _boundPlayer?.removeListener(_onPlayerChanged);
      _boundPlayer = player;
      player.addListener(_onPlayerChanged);
      _onPlayerChanged();
    }
  }

  @override
  void dispose() {
    _boundPlayer?.removeListener(_onPlayerChanged);
    _discSpin.dispose();
    _tonearm.dispose();
    _lyricScroll.dispose();
    _queueAnchor.dispose();
    super.dispose();
  }

  /// 播放状态变化时同步唱片旋转与唱针角度。
  void _onPlayerChanged() {
    final playing = _boundPlayer?.isPlaying ?? false;
    if (playing) {
      if (!_discSpin.isAnimating) _discSpin.repeat();
    } else if (_discSpin.isAnimating) {
      _discSpin.stop();
    }
    _tonearm.animateTo(
      playing ? 1 : 0,
      curve: Curves.easeOutCubic,
    );
  }

  // —— 歌词 ——

  String _lyricKeyOf(Song? song) {
    if (song == null) return '';
    return '${song.id}|${song.title}|${song.artist}';
  }

  /// 在 build 中调用：歌曲身份变化时启动一次取词。
  void _maybeLoadLyric(Song? song) {
    final key = _lyricKeyOf(song);
    if (key == _loadedLyricKey) return;
    _loadedLyricKey = key;
    _lines = const [];
    _lyricScrollIndex = -1;
    _isLoadingLyrics = song != null && key.isNotEmpty;
    // build 期间不能 setState：下一帧渲染加载态
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    unawaited(_loadLyric(song));
  }

  Future<void> _loadLyric(Song? song) async {
    final token = ++_fetchToken;
    final key = _lyricKeyOf(song);
    if (song == null || key.isEmpty) return;
    try {
      String? text;
      String? translation;
      // 先取好 Provider 引用：后面有 await，避免跨 await 使用 BuildContext。
      final kugou = context.read<KugouProvider>();
      await SongMatchRepository().ensureLoaded();
      final matchInfo = matchInfoForSong(song);
      final preferOnlineLyrics = matchInfo?.preferOnlineLyrics == true;

      // 1) 本地歌曲：优先读内嵌歌词
      if (!song.isOnline && !song.isCloud && !preferOnlineLyrics) {
        var path = song.localPath;
        if (path != null && path.isNotEmpty) {
          if (path.startsWith('file://')) path = Uri.parse(path).toFilePath();
          final embedded = await LocalLyricLoader.loadForAudioAsync(path);
          if (embedded != null && embedded.isNotEmpty) text = embedded;
        }
      }

      // 2) 在线歌词（换源模式同样走脚本回源）
      if (text == null) {
        final searchName = song.artist != '未知艺术家'
            ? '${song.title} ${song.artist}'
            : song.title;
        final matchedHash = (matchInfo != null && matchInfo.isMatched)
            ? matchInfo.hash
            : null;
        final lyric = await kugou.getLyric(
          matchedHash ?? (song.isOnline ? song.id : ''),
          songName: searchName,
          fmt: 'lrc',
        );
        text = lyric?.displayLyric;
        translation = lyric?.translatedContent;
      }

      if (!mounted || token != _fetchToken) return;
      if (text == null || text.isEmpty) {
        setState(() {
          _lines = const [];
          _isLoadingLyrics = false;
        });
        return;
      }

      final parsed = await parseLyricOffMainThread(
        text,
        translationText: translation,
      );
      if (!mounted || token != _fetchToken) return;
      // 期间切歌则丢弃迟到结果（_loadedLyricKey 已在 _maybeLoadLyric 更新）。
      if (key != _loadedLyricKey) return;
      setState(() {
        _lines = LyricCreditFilter.filterLines(parsed);
        _isLoadingLyrics = false;
      });
    } catch (_) {
      if (mounted && token == _fetchToken) {
        setState(() {
          _lines = const [];
          _isLoadingLyrics = false;
        });
      }
    }
  }

  /// 二分定位当前歌词行。
  int _lineIndexAt(Duration position) {
    if (_lines.isEmpty) return 0;
    final ms = position.inMilliseconds;
    var lo = 0;
    var hi = _lines.length - 1;
    var ans = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_lines[mid].startTime <= ms) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  void _scheduleLyricScroll(int index, double itemExtent) {
    if (index == _lyricScrollIndex) return;
    _lyricScrollIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_lyricScroll.hasClients) return;
      final target = (index * itemExtent).clamp(
        0.0,
        _lyricScroll.position.maxScrollExtent,
      ).toDouble();
      _lyricScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // —— 构建 ——

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final song = player.currentSong;
    _maybeLoadLyric(song);

    if (song == null) {
      return Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: const Center(
          child: Text('还没有正在播放的歌曲', style: TextStyle(color: Colors.white54)),
        ),
      );
    }

    final isFavorite = _isFavorite(context, song);

    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      body: Stack(
        fit: StackFit.expand,
        children: [
          _buildBackground(song),
          SafeArea(
            child: Column(
              children: [
                _buildTopBar(context, player, song),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: _showLyrics
                        ? KeyedSubtree(
                            key: const ValueKey('netease-lyrics'),
                            child: _buildLyricsPane(context, player),
                          )
                        : KeyedSubtree(
                            key: const ValueKey('netease-disc'),
                            child: _buildDiscPane(context, song),
                          ),
                  ),
                ),
                _buildBottomChrome(
                  context,
                  player,
                  song,
                  isFavorite: isFavorite,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _isFavorite(BuildContext context, Song song) {
    if (song.isOnline) {
      return context.watch<FavoritesProvider>().isFavorite(song.id);
    }
    return context.watch<LocalFavoritesProvider>().isFavorite(song.id);
  }

  Future<void> _toggleFavorite(Song song) async {
    if (!song.isOnline) {
      context.read<LocalFavoritesProvider>().toggleFavorite(song.id);
      return;
    }
    // 网易云平台歌曲：收藏落进网易云账号的「我喜欢的音乐」，需先登录网易云。
    if (song.effectivePlatform == 'netease' &&
        !NeteaseAccountService.instance.isLoggedIn) {
      final ok = await showNeteaseLoginSheet(context);
      if (!ok || !mounted) return;
    }
    if (!mounted) return;
    await context.read<FavoritesProvider>().toggleFavorite(song);
  }

  Widget _buildBackground(Song song) {
    final artwork = song.artworkUri;
    // 背景整棵子树（含全屏高斯模糊）在转场 / 唱片旋转期间稳定不变，用
    // RepaintBoundary 缓存成独立图层：转场逐帧重建与唱片逐帧旋转都不会让
    // 42dp 的全屏模糊重新栅格化，这是"进入卡顿 / 掉帧"的主因。sigma 从 42
    // 降到 30，观感几乎无损，模糊开销显著下降。
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (artwork != null && artwork.isNotEmpty)
            ImageFiltered(
              imageFilter: ui.ImageFilter.blur(
                sigmaX: 30,
                sigmaY: 30,
                tileMode: TileMode.decal,
              ),
              child: PlayerArtworkImage(artworkUri: artwork, isFill: true),
            )
          else
            const ColoredBox(color: Color(0xFF1C1C1E)),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.28),
                  Colors.black.withValues(alpha: 0.72),
                  Colors.black.withValues(alpha: 0.9),
                ],
                stops: const [0.0, 0.55, 1.0],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    PlayerProvider player,
    Song song,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 0),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.keyboard_arrow_down, size: 28),
            color: Colors.white,
            tooltip: '收起',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  song.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.more_horiz),
            color: Colors.white70,
            tooltip: '更多',
            onPressed: () => _showMoreMenu(context, player),
          ),
        ],
      ),
    );
  }

  Widget _buildDiscPane(BuildContext context, Song song) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _showLyrics = true),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = math.min(
            constraints.maxWidth * 0.8,
            constraints.maxHeight * 0.86,
          );
          return Center(
            child: SizedBox(
              width: size,
              height: size,
              // 唱片盒接入封面形变登记簿：展开 / 收起时小封面从迷你条飞到
              // 唱片中心（或反向飞回），不再"整页淡入 + 封面另起"。
              // 可见封面是盒内 0.56 大小的圆形专辑图，故终点单侧内缩
              // (1-0.56)/2 = 0.22，形变层据此把终点收到那个正圆上。
              child: PlayerCoverSlot(
                songId: song.id,
                artworkUri: song.artworkUri,
                fallbackFilePath: song.localPath,
                iconSize: 48,
                placeholderColor: const Color(0xFF2A2A2A),
                shadowColor: Colors.black,
                // 歌词页没有可见封面，转场不接管（避免收起时飞出幻影封面）。
                eligible: () => !_showLyrics,
                settledScale: 1.0,
                settledAnchor: Alignment.center,
                settledInsetRatio: 0.22,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    // 黑胶唱片（播放时旋转）。整张唱片用 RepaintBoundary 缓存成
                    // 图层后只做旋转变换，逐帧旋转不再重新栅格化唱片内容。
                    AnimatedBuilder(
                      animation: _discSpin,
                      child: RepaintBoundary(
                        child: _buildVinyl(context, song, size),
                      ),
                      builder: (context, child) => Transform.rotate(
                        angle: _discSpin.value * 2 * math.pi,
                        child: child,
                      ),
                    ),
                    // 唱针
                    Positioned(
                      top: -size * 0.08,
                      right: -size * 0.05,
                      child: AnimatedBuilder(
                        animation: _tonearm,
                        builder: (context, _) {
                          // 暂停时抬起（正角度外撇），播放时落下贴住唱片
                          final angle = 0.62 - 0.34 * _tonearm.value;
                          return Transform.rotate(
                            alignment: Alignment.topRight,
                            angle: angle,
                            child: SizedBox(
                              width: size * 0.36,
                              height: size * 0.54,
                              child: CustomPaint(painter: _TonearmPainter()),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildVinyl(BuildContext context, Song song, double size) {
    final artwork = song.artworkUri;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFF080808),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.5),
            blurRadius: 32,
            spreadRadius: 6,
          ),
        ],
      ),
      child: Center(
        child: Container(
          width: size * 0.64,
          height: size * 0.64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFF161616),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.06),
              width: 6,
            ),
          ),
          child: Center(
            child: ClipOval(
              child: SizedBox(
                width: size * 0.56,
                height: size * 0.56,
                child: artwork != null && artwork.isNotEmpty
                    ? PlayerArtworkImage(artworkUri: artwork)
                    : ColoredBox(
                        color: const Color(0xFF2A2A2A),
                        child: Icon(
                          Icons.music_note,
                          color: Colors.white.withValues(alpha: 0.4),
                          size: size * 0.2,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLyricsPane(BuildContext context, PlayerProvider player) {
    if (_isLoadingLyrics) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 2.4,
            color: Colors.white70,
          ),
        ),
      );
    }
    if (_lines.isEmpty) {
      return Center(
        child: Text(
          '暂无歌词',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.5),
            fontSize: 15,
          ),
        ),
      );
    }
    const double itemExtent = 58;
    return LayoutBuilder(
      builder: (context, constraints) {
        final centerPadding = math.max(
          0.0,
          constraints.maxHeight / 2 - itemExtent / 2,
        );
        return GestureDetector(
          // 点空白处回到唱片页
          behavior: HitTestBehavior.translucent,
          onTap: () => setState(() => _showLyrics = false),
          child: ValueListenableBuilder<Duration>(
            valueListenable: player.positionNotifier,
            builder: (context, position, _) {
              final index = _lineIndexAt(position);
              _scheduleLyricScroll(index, itemExtent);
              return ListView.builder(
                controller: _lyricScroll,
                padding: EdgeInsets.symmetric(vertical: centerPadding),
                physics: const BouncingScrollPhysics(),
                itemExtent: itemExtent,
                itemCount: _lines.length,
                itemBuilder: (context, i) {
                  final active = i == index;
                  final line = _lines[i];
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => player.seek(
                      Duration(milliseconds: line.startTime),
                      forceNotify: true,
                    ),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: Text(
                          line.text,
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: active ? 19 : 15,
                            height: 1.3,
                            fontWeight: active
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: active
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.36),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildBottomChrome(
    BuildContext context,
    PlayerProvider player,
    Song song, {
    required bool isFavorite,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: isFavorite ? '取消喜欢' : '喜欢',
              icon: Icon(
                isFavorite ? Icons.favorite : Icons.favorite_border,
                color: isFavorite ? const Color(0xFFFF4D4F) : Colors.white70,
                size: 24,
              ),
              onPressed: () => _toggleFavorite(song),
            ),
            IconButton(
              tooltip: '评论',
              icon: const Icon(
                Icons.mode_comment_outlined,
                color: Colors.white70,
                size: 22,
              ),
              onPressed: () => showSongCommentsSheet(context, song),
            ),
            IconButton(
              tooltip: '定时关闭',
              icon: const Icon(
                Icons.bedtime_outlined,
                color: Colors.white70,
                size: 22,
              ),
              onPressed: () => showSleepTimerSheet(context: context, player: player),
            ),
            IconButton(
              tooltip: '更多',
              icon: const Icon(
                Icons.more_horiz,
                color: Colors.white70,
                size: 24,
              ),
              onPressed: () => _showMoreMenu(context, player),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: PlayerSeekBar(
            position: player.position,
            duration: player.duration ?? song.duration,
            activeColor: Colors.white,
            inactiveColor: Colors.white.withValues(alpha: 0.24),
            labelColor: Colors.white.withValues(alpha: 0.6),
            isPlaying: player.isPlaying,
            speed: player.speed,
            onSeekStart: () {
              _wasPlayingBeforeSeek = player.isPlaying;
              player.pauseForSeek();
            },
            onSeekEnd: (value) async {
              await player.seek(value, forceNotify: true);
              if (_wasPlayingBeforeSeek) await player.resume();
            },
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              IconButton(
                tooltip: _loopTooltip(player.loopMode),
                icon: Icon(
                  _loopIcon(player.loopMode),
                  color: player.loopMode == AppLoopMode.off
                      ? Colors.white54
                      : Colors.white,
                  size: 22,
                ),
                onPressed: () => player.cyclePlayMode(),
              ),
              IconButton(
                tooltip: '上一首',
                iconSize: 34,
                icon: const Icon(Icons.skip_previous, color: Colors.white),
                onPressed: () => player.previous(),
              ),
              GestureDetector(
                onTap: () => player.isPlaying ? player.pause() : player.resume(),
                child: Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.85),
                      width: 1.6,
                    ),
                  ),
                  child: Icon(
                    player.isPlaying ? Icons.pause : Icons.play_arrow,
                    color: Colors.white,
                    size: 32,
                  ),
                ),
              ),
              IconButton(
                tooltip: '下一首',
                iconSize: 34,
                icon: const Icon(Icons.skip_next, color: Colors.white),
                onPressed: () => player.next(),
              ),
              IconButton(
                tooltip: '播放列表',
                icon: const Icon(
                  Icons.queue_music,
                  color: Colors.white70,
                  size: 24,
                ),
                onPressed: () => _showQueue(context),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  IconData _loopIcon(AppLoopMode mode) {
    switch (mode) {
      case AppLoopMode.one:
        return Icons.repeat_one;
      case AppLoopMode.all:
      case AppLoopMode.off:
        return Icons.repeat;
    }
  }

  String _loopTooltip(AppLoopMode mode) {
    switch (mode) {
      case AppLoopMode.one:
        return '单曲循环';
      case AppLoopMode.all:
        return '列表循环';
      case AppLoopMode.off:
        return '顺序播放';
    }
  }

  /// 播放列表弹层：直接复用播放页的面板组件。
  void _showQueue(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.62,
        child: PlayerPlaylistView(scrollAnchor: _queueAnchor),
      ),
    );
  }

  /// 更多菜单：歌曲信息 / 播放速度 / 定时关闭 / 播放与输出。
  void _showMoreMenu(BuildContext context, PlayerProvider player) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('歌曲信息'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(builder: (_) => const SongInfoPage()),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.speed),
              title: const Text('播放速度'),
              subtitle: Text('${player.speed}x'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showSpeedPickerDialog(
                  context: context,
                  currentSpeed: player.speed,
                  onSelected: player.setSpeed,
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('定时关闭'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showSleepTimerSheet(context: context, player: player);
              },
            ),
            ListTile(
              leading: const Icon(Icons.cast),
              title: const Text('播放与输出'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showPlaybackCenterSheet(context);
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 唱针：转轴圆 + 支臂 + 针头。
class _TonearmPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final pivot = Offset(size.width - 10, 10);
    final end = Offset(size.width * 0.2, size.height - 10);
    final armPaint = Paint()
      ..color = const Color(0xFFE6E6E6)
      ..strokeWidth = math.max(3.0, size.width * 0.07)
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(pivot, end, armPaint);
    canvas.drawCircle(pivot, size.width * 0.12, Paint()..color = const Color(0xFFBFBFBF));
    canvas.drawCircle(
      pivot,
      size.width * 0.05,
      Paint()..color = const Color(0xFF3A3A3A),
    );
    canvas.drawCircle(end, size.width * 0.065, Paint()..color = const Color(0xFFE6E6E6));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
