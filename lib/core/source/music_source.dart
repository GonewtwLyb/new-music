import '../../data/models/song.dart';
import 'quality_map.dart';
import 'source_capabilities.dart';
import 'source_mode.dart';

/// 播放地址解析结果。
class ResolvedUrl {
  final String url;
  final AudioQuality actual;
  final String actualCode;
  final bool isTrial;

  /// true 表示主音源失败后由酷狗回落拿到。
  final bool fromFallback;

  /// 脚本源可能要求特定请求头（如 Referer）。
  final Map<String, String>? headers;

  const ResolvedUrl({
    required this.url,
    required this.actual,
    required this.actualCode,
    this.isTrial = false,
    this.fromFallback = false,
    this.headers,
  });

  factory ResolvedUrl.fromCode({
    required String url,
    required String code,
    bool isTrial = false,
    bool fromFallback = false,
    Map<String, String>? headers,
  }) {
    final actual = audioQualityFromScript(code) ??
        audioQualityFromCode(code) ??
        AudioQuality.standard;
    return ResolvedUrl(
      url: url,
      actual: actual,
      actualCode: code,
      isTrial: isTrial,
      fromFallback: fromFallback,
      headers: headers,
    );
  }
}

enum SourcePlaylistKind { playlist, rank, album }

/// 跨源目录引用：歌单 / 排行榜 / 专辑。
class PlaylistRef {
  final SourcePlaylistKind kind;
  final String id;
  final int rankCid;
  final int page;

  const PlaylistRef({
    required this.kind,
    required this.id,
    this.rankCid = 0,
    this.page = 1,
  });

  factory PlaylistRef.playlist(String id, {int page = 1}) =>
      PlaylistRef(kind: SourcePlaylistKind.playlist, id: id, page: page);

  factory PlaylistRef.rank(String id, {int rankCid = 0}) =>
      PlaylistRef(kind: SourcePlaylistKind.rank, id: id, rankCid: rankCid);

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'id': id,
        'rankCid': rankCid,
        'page': page,
      };
}

/// 目录卡片：歌单 / 精选 / 每日推荐统一结构。
class PlaylistCard {
  final String id;
  final String name;
  final String? coverUrl;
  final String? description;
  final String? creator;
  final int trackCount;
  final List<Song> songs;
  final SourcePlaylistKind kind;

  const PlaylistCard({
    required this.id,
    required this.name,
    this.coverUrl,
    this.description,
    this.creator,
    this.trackCount = 0,
    this.songs = const [],
    this.kind = SourcePlaylistKind.playlist,
  });

  PlaylistRef get ref => PlaylistRef(kind: kind, id: id);
}

class Rank {
  final String id;
  final String name;
  final String? coverUrl;
  final int songCount;
  final String? updateFrequency;

  const Rank({
    required this.id,
    required this.name,
    this.coverUrl,
    this.songCount = 0,
    this.updateFrequency,
  });

  PlaylistRef get ref => PlaylistRef.rank(id);
}

enum SourceHealthStatus { unknown, healthy, degraded, down }

class SourceHealth {
  final SourceHealthStatus status;
  final String message;
  final DateTime at;

  const SourceHealth({
    required this.status,
    required this.message,
    required this.at,
  });

  factory SourceHealth.unknown() => SourceHealth(
        status: SourceHealthStatus.unknown,
        message: '尚未检测',
        at: DateTime.now(),
      );

  factory SourceHealth.healthy(String message) => SourceHealth(
        status: SourceHealthStatus.healthy,
        message: message,
        at: DateTime.now(),
      );

  factory SourceHealth.degraded(String message) => SourceHealth(
        status: SourceHealthStatus.degraded,
        message: message,
        at: DateTime.now(),
      );

  factory SourceHealth.down(String message) => SourceHealth(
        status: SourceHealthStatus.down,
        message: message,
        at: DateTime.now(),
      );
}

class SourceException implements Exception {
  final String message;

  const SourceException(this.message);

  @override
  String toString() => message;
}

/// 上层唯一依赖的音源抽象。
abstract class MusicSource {
  String get id;
  String get displayName;
  SourceMode get mode;

  Set<Cap> get capabilities;
  AudioQuality get maxSupportedQuality;

  Future<List<Song>> search(String keyword, {int page = 1});

  Future<ResolvedUrl?> getSongUrl(Song song, AudioQuality want);

  Future<String?> getLyric(Song song);

  Future<String?> getCover(Song song);

  Future<List<Rank>?> getRankList();

  Future<List<PlaylistCard>?> getFeaturedPlaylists({int page = 1});

  Future<List<PlaylistCard>?> getDailyRecommend();

  Future<List<Song>?> getPlaylist(PlaylistRef ref);

  Stream<SourceHealth> get health;
}
