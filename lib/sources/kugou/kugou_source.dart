import 'dart:async';

import '../../core/source/music_source.dart';
import '../../core/source/quality_map.dart';
import '../../core/source/song_identity.dart';
import '../../core/source/source_capabilities.dart';
import '../../core/source/source_mode.dart';
import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';

/// 酷狗后端薄封装：只转发，不改变任何酷狗行为。
class KugouSource implements MusicSource {
  final KugouApiClient _api = KugouApiClient();
  final StreamController<SourceHealth> _health =
      StreamController<SourceHealth>.broadcast();

  @override
  String get id => 'kugou';

  @override
  String get displayName => '酷狗音乐';

  @override
  SourceMode get mode => SourceMode.kugou;

  @override
  Set<Cap> get capabilities => const {
        Cap.search,
        Cap.songUrl,
        Cap.lyric,
        Cap.cover,
        Cap.rankList,
        Cap.featured,
        Cap.dailyPublic,
        Cap.playlistDetail,
        Cap.account,
        Cap.login,
        Cap.vipQuality,
        Cap.cloudDisk,
        Cap.personalFm,
        Cap.listenTogether,
        Cap.comment,
        Cap.mv,
        Cap.artist,
        Cap.album,
        Cap.audiobook,
      };

  @override
  AudioQuality get maxSupportedQuality => AudioQuality.viper;

  @override
  Stream<SourceHealth> get health => _health.stream;

  void _ok() {
    if (!_health.isClosed) {
      _health.add(SourceHealth.healthy('酷狗服务正常'));
    }
  }

  void _fail(Object error) {
    if (!_health.isClosed) {
      _health.add(SourceHealth.down(error.toString()));
    }
  }

  Song _toSong(KugouSongDetail detail) {
    return detail.toSong().copyWith(platform: 'kugou', source: 'kugou');
  }

  @override
  Future<List<Song>> search(String keyword, {int page = 1}) async {
    try {
      final result = await _api.search(keyword, page: page);
      _ok();
      return result?.songs.map(_toSong).toList() ?? const [];
    } catch (e) {
      _fail(e);
      rethrow;
    }
  }

  @override
  Future<ResolvedUrl?> getSongUrl(Song song, AudioQuality want) async {
    try {
      var target = song;
      if (song.effectivePlatform != 'kugou') {
        final matched = await matchSong(song);
        if (matched == null) return null;
        target = matched;
      }
      final hash = target.sourceId ?? target.id;
      final result = await _api.getSongUrlWithFallback(
        hash,
        quality: want.value,
        albumId: target.albumId,
        albumAudioId: target.albumAudioId,
      );
      if (result == null || result.url.isEmpty) return null;
      _ok();
      final code = result.quality.isEmpty ? want.value : result.quality;
      return ResolvedUrl.fromCode(
        url: result.url,
        code: code,
        isTrial: result.isTrial,
      );
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  /// 脚本歌曲回落酷狗：按“歌名 + 歌手”搜索并打分。
  Future<Song?> matchSong(Song song) async {
    final query = '${song.title} ${song.artist}'.trim();
    if (query.isEmpty) return null;
    try {
      final result = await _api.search(query, page: 1, pagesize: 20);
      if (result == null || result.songs.isEmpty) return null;

      KugouSongDetail? best;
      var bestScore = 0.0;
      for (final detail in result.songs) {
        final score = _score(song, detail);
        if (score > bestScore) {
          bestScore = score;
          best = detail;
        }
      }
      if (best == null || bestScore < 0.55) return null;
      return _toSong(best);
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  double _score(Song song, KugouSongDetail detail) {
    final title = _norm(song.title);
    final artist = _norm(song.artist);
    final album = _norm(song.album);
    final targetTitle = _norm(detail.songName);
    final targetArtist = _norm(detail.artistName ?? '');
    final targetAlbum = _norm(detail.albumName ?? '');

    var score = 0.0;
    if (title.isNotEmpty && title == targetTitle) {
      score += 0.55;
    } else if (title.isNotEmpty &&
        targetTitle.isNotEmpty &&
        (targetTitle.contains(title) || title.contains(targetTitle))) {
      score += 0.35;
    }
    if (artist.isNotEmpty &&
        targetArtist.isNotEmpty &&
        (targetArtist.contains(artist) || artist.contains(targetArtist))) {
      score += 0.30;
    }
    if (album.isNotEmpty && album == targetAlbum) score += 0.10;
    if (song.duration.inSeconds > 0 &&
        (detail.duration - song.duration.inSeconds).abs() <= 3) {
      score += 0.10;
    }
    return score;
  }

  String _norm(String raw) {
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'[\s\-_/\\()（）\[\]【】]'), '')
        .trim();
  }

  @override
  Future<String?> getLyric(Song song) async {
    try {
      final lyric = await _api.getLyric(
        song.rawSourceId,
        songName: song.title,
      );
      _ok();
      return lyric?.displayLyric;
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  @override
  Future<String?> getCover(Song song) async {
    if (song.artworkUri != null && song.artworkUri!.isNotEmpty) {
      return song.artworkUri;
    }
    try {
      final detail = await _api.getSongDetail(song.rawSourceId);
      _ok();
      return detail?.artworkUri;
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  @override
  Future<List<Rank>?> getRankList() async {
    try {
      final result = await _api.getRankList();
      _ok();
      if (result == null) return null;
      return result.ranks
          .map(
            (rank) => Rank(
              id: rank.id,
              name: rank.name,
              coverUrl: rank.coverUrl,
              songCount: rank.songCount,
            ),
          )
          .toList();
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  @override
  Future<List<PlaylistCard>?> getFeaturedPlaylists({int page = 1}) async {
    try {
      final result = await _api.getPlaylist(page: page);
      _ok();
      return result?.playlistList
          .map(
            (item) => PlaylistCard(
              id: item.id,
              name: item.name,
              coverUrl: item.coverUrl,
              description: item.description,
              trackCount: item.songCount,
            ),
          )
          .toList();
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  @override
  Future<List<PlaylistCard>?> getDailyRecommend() async {
    try {
      final songs = await _api.getRecommendDaily();
      _ok();
      if (songs == null) return null;
      return [
        PlaylistCard(
          id: 'kugou_daily',
          name: '每日推荐',
          songs: songs.map(_toSong).toList(),
          trackCount: songs.length,
        )
      ];
    } catch (e) {
      _fail(e);
      return null;
    }
  }

  @override
  Future<List<Song>?> getPlaylist(PlaylistRef ref) async {
    try {
      if (ref.kind == SourcePlaylistKind.rank) {
        final songs = await _api.getRankAudio(
          rankId: ref.id,
          rankCid: ref.rankCid,
          page: 1,
          pagesize: 1000,
        );
        _ok();
        return songs?.map(_toSong).toList();
      }
      final result = await _api.getPlaylistSongs(ref.id);
      _ok();
      return result?.songs.map(_toSong).toList();
    } catch (e) {
      _fail(e);
      return null;
    }
  }
}
