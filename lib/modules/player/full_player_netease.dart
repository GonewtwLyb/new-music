// 网易云音乐风格播放页。
//
// 布局对齐网易云「黑胶唱片」播放页：
//   * 唱片页：模糊封面背景 + 黑胶唱片（细密沟槽 + 斜向反光，播放时旋转）+
//     居中唱臂（顶部圆形转轴 + 细弯曲支臂 + 斜置唱头，暂停抬起 / 播放落下）；
//   * 歌词页：居中大字歌词（当前行加粗高亮、其余压暗，点行跳转播放位置）；
//   * 两页用 PageView 承载，左右滑动切换（点唱片 / 点歌词空白也能互切）；
//   * 底部 chrome：喜欢 / 下载 / 更多 → 进度条（含时间）→
//     循环模式 · 上一曲 · 播放暂停 · 下一曲 · 播放列表；
//   * 顶栏：下箭头收起、歌名与歌手（带 ›）、右侧分享。
//
// 歌词管线与 car_mode_lyric_bar.dart 同源：本地内嵌歌词 → KugouProvider
// （在线/按歌名搜索兜底）→ parseLyricOffMainThread 解析成 LyricLine，
// positionNotifier（~200ms）驱动行定位与滚动。

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/services/desktop_lyric_service.dart'
    show parseLyricOffMainThread;
import '../../core/build_flags.dart';
import '../../core/services/song_download_service.dart';
import '../../core/utils/app_toast.dart';
import '../../core/utils/local_lyric_loader.dart';
import '../../data/models/song.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/song_match_repository.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/local_favorites_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/song_match_provider.dart';
import '../../widgets/apple_lyrics/models/lyric_line.dart';
import '../../widgets/apple_lyrics/utils/lyric_credit_filter.dart';
import '../../widgets/player_artwork_image.dart';
import '../../widgets/player_playlist_view.dart';
import '../../widgets/player_seek_bar.dart';
import 'full_player_route.dart';
import 'player_cover_morph_layer.dart';
import 'comment_compose_sheet.dart';
import 'comments_view.dart';
import 'playback_center_sheet.dart';
import 'sleep_timer_sheet.dart';
import 'song_info_page.dart';
import 'speed_picker_sheet.dart';
import 'widgets/song_danmaku_host.dart';

class NeteaseStyleFullPlayer extends StatefulWidget {
  const NeteaseStyleFullPlayer({super.key});

  @override
  State<NeteaseStyleFullPlayer> createState() => _NeteaseStyleFullPlayerState();
}

class _NeteaseStyleFullPlayerState extends State<NeteaseStyleFullPlayer>
    with TickerProviderStateMixin {
  /// 黑胶唱片旋转：用 Ticker 手动推进并节流到约 30fps，24s 一圈时每帧仅
  /// 转 ~0.5°，肉眼依然顺滑，却把高刷屏（120Hz）逐帧合成整屏的压力大幅降
  /// 低——这是本页掉帧的主要来源。用 [ValueNotifier] 只驱动旋转变换，不 setState。
  late final Ticker _spinTicker;

  /// 唱片已转圈数（0~1 循环），由 [_spinTicker] 推进、驱动旋转角。
  final ValueNotifier<double> _discTurns = ValueNotifier<double>(0.0);

  /// 旋转节流用：上一次推进时的 Ticker 累计时间。
  Duration _spinLastElapsed = Duration.zero;

  /// 唱片一圈时长（秒）。
  static const double _discPeriodSeconds = 24.0;

  /// 唱针落下/抬起（0 = 抬起，1 = 贴住唱片）。
  late final AnimationController _tonearm;

  /// 当前是否展示歌词页（由 PageView 当前页驱动）。
  bool _showLyrics = false;

  /// 唱片 / 歌词两页的横向分页控制器（左右滑动切换）。
  late final PageController _pageController;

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
    _spinTicker = createTicker(_onSpinTick);
    _tonearm = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _pageController = PageController();
    // 深链「切歌词」指挥口：播放页已开着时，点媒体卡片等来源可通过它原地切到歌词页。
    registerPlayerLyricsCommand(_goLyrics);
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
    unregisterPlayerLyricsCommand(_goLyrics);
    _boundPlayer?.removeListener(_onPlayerChanged);
    _spinTicker.dispose();
    _discTurns.dispose();
    _tonearm.dispose();
    _pageController.dispose();
    _lyricScroll.dispose();
    _queueAnchor.dispose();
    super.dispose();
  }

  /// 深链切歌词：把当前页原地切到歌词页（若已在歌词页则幂等）。
  void _goLyrics() {
    if (!mounted) return;
    if (!_showLyrics) setState(() => _showLyrics = true);
    _gotoPage(1);
  }

  /// 程序化切换唱片(0) / 歌词(1) 两页；日常切换由左右滑动完成。
  void _gotoPage(int index) {
    if (!_pageController.hasClients) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  /// 分享当前歌曲（标题 - 歌手）。
  Future<void> _shareSong(Song song) async {
    final text = song.artist == '未知艺术家'
        ? song.title
        : '${song.title} - ${song.artist}';
    try {
      await SharePlus.instance.share(ShareParams(text: text));
    } catch (_) {}
  }

  /// 下载当前歌曲（解析播放链接后保存到本机）。
  Future<void> _downloadSong(Song song) async {
    if (SongDownloadService.isDownloading(song.id)) {
      showToast('正在下载：${song.title}', long: true);
      return;
    }
    showToast('开始下载：${song.title}', long: true);
    final path = await SongDownloadService.download(song);
    if (!mounted) return;
    if (path != null) {
      showToast('已保存：$path', long: true);
    } else {
      showToast('下载失败', long: true);
    }
  }

  /// 播放状态变化时同步唱片旋转与唱针角度。
  void _onPlayerChanged() {
    final playing = _boundPlayer?.isPlaying ?? false;
    if (playing) {
      _startSpin();
    } else {
      _stopSpin();
    }
    _tonearm.animateTo(playing ? 1 : 0, curve: Curves.easeOutCubic);
  }

  /// 每帧回调：把累计时间节流到约 30fps 再推进旋转角，降低高刷屏合成压力。
  void _onSpinTick(Duration elapsed) {
    final delta = elapsed - _spinLastElapsed;
    if (delta < const Duration(milliseconds: 33)) return;
    _spinLastElapsed = elapsed;
    final inc = delta.inMicroseconds / (1e6 * _discPeriodSeconds);
    _discTurns.value = (_discTurns.value + inc) % 1.0;
  }

  void _startSpin() {
    if (_spinTicker.isActive) return;
    _spinLastElapsed = Duration.zero;
    _spinTicker.start();
  }

  void _stopSpin() {
    if (_spinTicker.isActive) _spinTicker.stop();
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
      final target = (index * itemExtent)
          .clamp(0.0, _lyricScroll.position.maxScrollExtent)
          .toDouble();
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
                  // 唱片 ↔ 歌词改由 PageView 承载：左右滑动即可切换
                  //（点唱片 / 点歌词空白处的程序化切换也走同一控制器）。
                  child: PageView(
                    controller: _pageController,
                    onPageChanged: (index) =>
                        setState(() => _showLyrics = index == 1),
                    children: [
                      _buildDiscPane(context, song),
                      _buildLyricsPane(context, player),
                    ],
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

  /// 收藏当前歌曲，并给出「本地 / 云端（酷狗 / 网易云）」平台提示。
  /// 统一走 [toggleFavoriteWithPlatformHint]，与各歌曲列表行红心同源。
  Future<void> _toggleFavorite(Song song) async {
    await toggleFavoriteWithPlatformHint(
      song: song,
      favorites: context.read<FavoritesProvider>(),
      localFavorites: context.read<LocalFavoritesProvider>(),
    );
  }

  Widget _buildBackground(Song song) {
    final artwork = song.artworkUri;
    // 背景整棵子树（含全屏高斯模糊）在转场 / 唱片旋转期间稳定不变，用
    // RepaintBoundary 缓存成独立图层：转场逐帧重建与唱片逐帧旋转都不会让
    // 全屏模糊重新栅格化，这是"进入卡顿 / 掉帧"的主因。sigma 从 42 降到 20，
    // 观感几乎无损，模糊采样开销进一步下降。
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (artwork != null && artwork.isNotEmpty)
            ImageFiltered(
              imageFilter: ui.ImageFilter.blur(
                sigmaX: 20,
                sigmaY: 20,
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

  Widget _buildTopBar(BuildContext context, PlayerProvider player, Song song) {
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
              children: [
                Text(
                  song.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.6),
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      size: 14,
                      color: Colors.white.withValues(alpha: 0.6),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.ios_share, size: 22),
            color: Colors.white,
            tooltip: '分享',
            onPressed: () => _shareSong(song),
          ),
        ],
      ),
    );
  }

  Widget _buildDiscPane(BuildContext context, Song song) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 点按唱片切到歌词页（左右滑动亦可）。
      onTap: () => _gotoPage(1),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = math.min(
            constraints.maxWidth * 0.76,
            constraints.maxHeight * 0.80,
          );
          return Center(
            child: SizedBox(
              width: size,
              height: size,
              // 唱片盒接入封面形变登记簿：展开 / 收起时小封面从迷你条飞到
              // 唱片中心（或反向飞回），不再"整页淡入 + 封面另起"。
              // 可见封面是盒内 0.56 大小的圆形专辑图，故终点单侧内缩
              // (1-0.56)/2 = 0.22，形变层据此把终点收到那个正圆上。
              //
              // 弹幕宿主铺在唱片盒上：开启歌曲弹幕后，弹幕从唱片区域飘过；
              // 关闭（或本地歌曲无弹幕池）时原样返回唱片，零额外层级/功耗。
              child: SongDanmakuHost(
                cover: PlayerCoverSlot(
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
                      // 图层后只做旋转变换；旋转由约 30fps 节流的 Ticker 推进，逐帧
                      // 只重算 Transform，不再重新栅格化唱片内容，也不拉满 120Hz。
                      ValueListenableBuilder<double>(
                        valueListenable: _discTurns,
                        child: RepaintBoundary(
                          child: _buildVinyl(context, song, size),
                        ),
                        builder: (context, turns, child) => Transform.rotate(
                          angle: turns * 2 * math.pi,
                          child: child,
                        ),
                      ),
                      // 唱针：经典唱臂（顶部居中圆形转轴 + 细弯支臂 + 斜置唱头），
                      // 转轴居屏幕水平正中、唱片上方，臂弯向右下、针尖落在标签区右上。
                      Positioned(
                        left: 0,
                        top: -size * 0.30,
                        width: size,
                        height: size * 0.56,
                        child: AnimatedBuilder(
                          animation: _tonearm,
                          builder: (context, child) {
                            // 暂停时绕转轴微微外抬，播放时落下贴合盘面（角度 0 = 参考图姿态）。
                            final angle = -0.30 * (1 - _tonearm.value);
                            return Transform.rotate(
                              // 与 _TonearmPainter 的转轴位置（0.50w, 0.29h）对齐。
                              alignment: const Alignment(0.0, -0.42),
                              angle: angle,
                              child: child,
                            );
                          },
                          child: RepaintBoundary(
                            child: CustomPaint(
                              size: Size(size, size * 0.56),
                              painter: _TonearmPainter(),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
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
        // 更深的哑光径向渐变，贴近真实黑胶的低反光质感。
        gradient: const RadialGradient(
          colors: [Color(0xFF1B1B1B), Color(0xFF141414), Color(0xFF0A0A0A)],
          stops: [0.0, 0.72, 1.0],
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 26,
            spreadRadius: 2,
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 黑胶同心沟槽 + 斜向反光 + 外沿倒角（随唱片一起旋转）。
          Positioned.fill(child: CustomPaint(painter: _VinylGroovePainter())),
          // 标签外一圈细暗环：把中心封面与沟槽区分隔开，增强层次。
          Container(
            width: size * 0.585,
            height: size * 0.585,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.55),
                width: size * 0.012,
              ),
            ),
          ),
          // 中心标签：专辑封面（圆形裁切）。
          ClipOval(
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
          // 中心轴孔。
          Container(
            width: size * 0.05,
            height: size * 0.05,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF050505),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.12),
                width: 1,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLyricsPane(BuildContext context, PlayerProvider player) {
    return _buildLyricBody(context, player);
  }

  Widget _buildLyricBody(BuildContext context, PlayerProvider player) {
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
    const double itemExtent = 60;
    return LayoutBuilder(
      builder: (context, constraints) {
        final centerPadding = math.max(
          0.0,
          constraints.maxHeight / 2 - itemExtent / 2,
        );
        return GestureDetector(
          // 点空白处回到唱片页（左右滑动亦可）。
          behavior: HitTestBehavior.translucent,
          onTap: () => _gotoPage(0),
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
                    // 点歌词行快进到该行起始时间。
                    onTap: () => player.seek(
                      Duration(milliseconds: line.startTime),
                      forceNotify: true,
                    ),
                    child: _buildLyricLine(line, active),
                  );
                },
              );
            },
          ),
        );
      },
    );
  }

  /// 单行歌词：居中堆叠文本。当前行白色加粗略大，其余灰色压暗；
  /// 无播放头箭头、无侧边细线、无右侧时间戳（对齐网易云歌词页）。
  Widget _buildLyricLine(LyricLine line, bool active) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text(
          line.text,
          maxLines: 2,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: active ? 20 : 16,
            height: 1.32,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: Colors.white.withValues(alpha: active ? 1.0 : 0.42),
          ),
        ),
      ),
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
        // 操作行：唱片页为「喜欢 / 评论 / 下载 / 更多」；歌词页收成
        // 「喜欢 · 评论 …… 更多」两端。
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _showLyrics
              ? Row(
                  children: [
                    _heartButton(isFavorite, song),
                    _commentButton(context, song),
                    const Spacer(),
                    _moreButton(context, player),
                  ],
                )
              : Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _heartButton(isFavorite, song),
                    _commentButton(context, song),
                    IconButton(
                      tooltip: '下载',
                      icon: const Icon(
                        Icons.download_rounded,
                        color: Colors.white70,
                        size: 24,
                      ),
                      onPressed: () => _downloadSong(song),
                    ),
                    _moreButton(context, player),
                  ],
                ),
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
                onTap: () =>
                    player.isPlaying ? player.pause() : player.resume(),
                child: Container(
                  width: 58,
                  height: 58,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                  ),
                  child: Icon(
                    player.isPlaying ? Icons.pause : Icons.play_arrow,
                    color: Colors.black,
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

  /// 「喜欢」按钮：共用唱片页 / 歌词页两端。
  Widget _heartButton(bool isFavorite, Song song) {
    return IconButton(
      tooltip: isFavorite ? '取消喜欢' : '喜欢',
      icon: Icon(
        isFavorite ? Icons.favorite : Icons.favorite_border,
        color: isFavorite ? const Color(0xFFFF4D4F) : Colors.white70,
        size: 24,
      ),
      onPressed: () => _toggleFavorite(song),
    );
  }

  /// 「评论」按钮：打开评论弹层（复用全仓统一的评论面板入口 [showSongCommentsSheet]，
  /// 与歌曲菜单「看评论」同一实现：可看热门/最新评论、楼中楼，并内置评论输入框）。
  Widget _commentButton(BuildContext context, Song song) {
    return IconButton(
      tooltip: '评论',
      icon: const Icon(
        Icons.mode_comment_outlined,
        color: Colors.white70,
        size: 24,
      ),
      onPressed: () => showSongCommentsSheet(context, song),
    );
  }

  /// 发弹幕：弹幕时间轴坐标 = 发送那一刻的播放位置。
  ///
  /// 复用评论托盘的「评论 / 弹幕」档位切换（[showCommentComposeSheet]），进入即
  /// 默认弹幕档；投递通道与其它风格同源（[SongDanmakuHost.deliverText]）。
  void _openDanmakuCompose() {
    final player = context.read<PlayerProvider>();
    final song = player.currentSong;
    if (song == null) return;
    if (!songDanmakuUsable(song)) {
      showToast('当前歌曲暂不支持弹幕', long: true);
      return;
    }
    showCommentComposeSheet(
      context,
      song: song,
      startInDanmakuMode: true,
      onDanmakuSent: (text) =>
          SongDanmakuHost.deliverText(text, song.id, player.position),
    );
  }

  /// 「更多」按钮：⋮，打开更多菜单。
  Widget _moreButton(BuildContext context, PlayerProvider player) {
    return IconButton(
      tooltip: '更多',
      icon: const Icon(Icons.more_horiz, color: Colors.white70, size: 24),
      onPressed: () => _showMoreMenu(context, player),
    );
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
                Navigator.of(
                  context,
                  rootNavigator: true,
                ).push(MaterialPageRoute(builder: (_) => const SongInfoPage()));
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
            // 歌曲弹幕开关：与设置页「屏幕与视频」、MD3 / AM 播放页是同一个开关。
            // 读静态镜像 ValueNotifier —— setter 写盘前就更新它，所以弹层与封面
            // 区弹幕层同时生效，不需要 setState。tv: 弹幕正文输入依赖软键盘，TV 包
            // 不挂载弹幕层，故此处也不显示。
            if (!kTvBuild)
              ValueListenableBuilder<bool>(
                valueListenable: SettingsRepository.songDanmakuEnabled,
                builder: (context, enabled, _) => SwitchListTile(
                  secondary: const Icon(Icons.subtitles_outlined),
                  title: const Text('歌曲弹幕'),
                  subtitle: Text(
                    enabled
                        ? '已开启 · 弹幕在封面区顶部滚动'
                        : '封面区顶部滚动显示这首歌的弹幕（本地歌曲无弹幕池）',
                  ),
                  value: enabled,
                  onChanged: (v) => SettingsRepository().setSongDanmakuEnabled(v),
                ),
              ),
            // 发弹幕入口：仅在线可发弹幕的歌曲、且未开启「只看弹幕」时出现
            //（与其它风格同一口径，见 songDanmakuUsable / songDanmakuReadOnly）。
            if (songDanmakuUsable(player.currentSong) &&
                !SettingsRepository.songDanmakuReadOnly.value)
              ListTile(
                leading: const Icon(Icons.subtitles_outlined),
                title: const Text('发弹幕'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _openDanmakuCompose();
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// 唱针：经典唱臂 —— 顶部居中的圆形转轴 + 近竖直的细支臂 + 肘部向右下的
/// 斜置唱头（headshell）+ 细针尖。转轴居屏幕水平正中、位于唱片上方，臂弯
/// 向右下、针尖落在标签区右上（贴合参考图）；形状静态，摆角由外层旋转驱动。
class _TonearmPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // 转轴（顶部居中）→ 肘部（近唱片上沿附近）→ 唱头端（标签区右上）。
    final pivot = Offset(w * 0.50, h * 0.29);
    final elbow = Offset(w * 0.545, h * 0.57);
    final head = Offset(w * 0.69, h * 0.88);
    final armWidth = math.max(2.2, w * 0.020);
    const armColor = Color(0xFFEDEDED);

    // 细弯曲支臂：转轴到肘部为近竖直的微弧，肘部到唱头端为斜向直段。
    final armPaint = Paint()
      ..color = armColor
      ..strokeWidth = armWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final armPath = Path()..moveTo(pivot.dx, pivot.dy);
    armPath.quadraticBezierTo(
      pivot.dx + w * 0.006,
      (pivot.dy + elbow.dy) / 2,
      elbow.dx,
      elbow.dy,
    );
    armPath.lineTo(head.dx, head.dy);
    canvas.drawPath(armPath, armPaint);

    // 斜置唱头（headshell）：沿「肘部→针尖」方向的末段加粗圆角块。
    final dir = head - elbow;
    final shellAngle = math.atan2(dir.dy, dir.dx);
    final shellLen = dir.distance * 0.42;
    canvas.save();
    canvas.translate(
      head.dx - math.cos(shellAngle) * shellLen,
      head.dy - math.sin(shellAngle) * shellLen,
    );
    canvas.rotate(shellAngle);
    final shell = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, -w * 0.040, shellLen, w * 0.080),
      Radius.circular(w * 0.035),
    );
    canvas.drawRRect(shell, Paint()..color = armColor);
    // 末端细针尖。
    canvas.drawLine(
      Offset(shellLen * 0.9, 0),
      Offset(shellLen * 1.35, w * 0.03),
      Paint()
        ..color = const Color(0xFFBDBDBD)
        ..strokeWidth = math.max(1.1, w * 0.010)
        ..strokeCap = StrokeCap.round,
    );
    canvas.restore();

    // 顶部圆形转轴：白色圆座 + 深色内芯。
    canvas.drawCircle(pivot, w * 0.055, Paint()..color = armColor);
    canvas.drawCircle(
      pivot,
      w * 0.028,
      Paint()..color = const Color(0xFF3A3A3A),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 黑胶：细密低对比同心沟槽 + 斜向反光 + 外沿倒角高光。随唱片一起旋转，
/// 用 RepaintBoundary 缓存，开销可忽略。
class _VinylGroovePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2;

    // 细密同心沟槽：更多、更细、极低对比的纹理，接近真实黑胶的细微纹路。
    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = Colors.white.withValues(alpha: 0.018);
    final grooveAccent = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = Colors.white.withValues(alpha: 0.035);
    const count = 96;
    for (var i = 0; i < count; i++) {
      final t = i / (count - 1);
      final rr = radius * (0.305 + 0.665 * t);
      canvas.drawCircle(center, rr, i % 6 == 0 ? grooveAccent : groove);
    }

    // 斜向反光：一道宽而柔的对角白色高光掠过盘面（左上→右下），
    // 模拟唱片在灯光下的一层油亮反光，打破纯同心环的"搓衣板"感。
    final sheen = Paint()
      ..shader = ui.Gradient.linear(
        Offset(radius * 0.10, 0.0),
        Offset(radius * 1.30, size.height),
        [
          Colors.white.withValues(alpha: 0.0),
          Colors.white.withValues(alpha: 0.075),
          Colors.white.withValues(alpha: 0.0),
        ],
        const [0.0, 0.5, 1.0],
      );
    canvas.drawCircle(center, radius * 0.985, sheen);

    // 外沿倒角：一条略宽的柔光圈 + 一条极细亮线，模拟外缘倒角高光。
    canvas.drawCircle(
      center,
      radius * 0.972,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = radius * 0.045
        ..color = Colors.white.withValues(alpha: 0.05),
    );
    canvas.drawCircle(
      center,
      radius * 0.995,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = radius * 0.010
        ..color = Colors.white.withValues(alpha: 0.13),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
