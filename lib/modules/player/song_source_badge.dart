import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/remote/remote_storage_config.dart';
import '../../core/source/audio_file_cache_service.dart';
import '../../core/source/song_identity.dart';
import '../../core/source/source_manager.dart';
import '../../core/source/source_mode_provider.dart';
import '../../data/models/song.dart';

/// 播放页音源信息标识：显示当前歌曲来自哪个平台、是脚本处理还是酷狗官方，
/// 以及换源模式下的直链缓存策略。可在音源设置里整体隐藏。
class SongSourceBadge extends StatelessWidget {
  const SongSourceBadge({
    super.key,
    required this.song,
    this.align = Alignment.centerLeft,
    this.color,
    this.dense = false,
  });

  final Song song;
  final Alignment align;
  final Color? color;

  /// 横屏/紧凑布局下降字号。
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final modeProvider = context.watch<SourceModeProvider>();
    if (!modeProvider.showSourceBadge) return const SizedBox.shrink();

    // 缓存索引变化（边播边缓存下满一首）时刷新「已缓存」标识。
    return ListenableBuilder(
      listenable: AudioFileCacheService.instance,
      builder: (context, _) {
        final manager = SourceManager.instance;
        final scriptSong = song.isOnline && manager.isScriptSong(song);
        final cached =
            song.isOnline && AudioFileCacheService.instance.isCached(song);
        final parts = <String>[
          _platformLabel,
          if (song.isOnline) scriptSong ? '脚本' : '酷狗官方',
          if (scriptSong) _strategyLabel(modeProvider.urlCacheStrategy),
          if (cached) '已缓存',
        ];
        final effectiveColor =
            color ?? Theme.of(context).colorScheme.onSurfaceVariant;

        return Align(
          alignment: align,
          child: Padding(
            padding: EdgeInsets.only(top: dense ? 2 : 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _icon(scriptSong),
                  size: dense ? 11 : 13,
                  color: effectiveColor.withValues(alpha: 0.8),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    parts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: effectiveColor,
                          fontSize: dense ? 10 : 11,
                          letterSpacing: 0.2,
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

  String get _platformLabel {
    if (song.isCloud) return '云盘';
    if (song.remoteType != SongRemoteType.none) return '远程';
    if (!song.isOnline) return '本地';
    return switch (song.effectivePlatform.toLowerCase()) {
      'kugou' || 'kg' => '酷狗',
      'kuwo' || 'kw' => '酷我',
      'qq' || 'tx' || 'tencent' => 'QQ音乐',
      'netease' || 'wy' => '网易云',
      'migu' || 'mg' => '咪咕',
      _ => '音源',
    };
  }

  IconData _icon(bool scriptSong) {
    if (!song.isOnline) return Icons.folder_rounded;
    return scriptSong ? Icons.code_rounded : Icons.verified_rounded;
  }

  static String _strategyLabel(UrlCacheStrategy strategy) {
    return switch (strategy) {
      UrlCacheStrategy.instant => '直链秒开',
      UrlCacheStrategy.shortTtl => '直链缓存',
      UrlCacheStrategy.disk => '直链持久化',
    };
  }
}
