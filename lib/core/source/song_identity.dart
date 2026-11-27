import 'dart:convert';

import '../../data/models/song.dart';

/// 跨平台歌曲身份。
///
/// 脚本歌曲的 [Song.id] 采用 `script::<scriptId>::<base64Url(rawId)>`，
/// 这样即使中间经过 `KugouSongDetail.toSong()` 丢失 platform 字段，
/// 仍能从 id 反解出脚本源与原始 hash。
class SongIdentity {
  static const String scriptPrefix = 'script::';

  final String platform;
  final String rawId;
  final String name;
  final String singer;
  final String album;
  final Duration duration;

  const SongIdentity({
    required this.platform,
    required this.rawId,
    required this.name,
    required this.singer,
    required this.album,
    required this.duration,
  });

  static String encodeScriptId(String platform, String rawId) {
    final encodedPlatform = Uri.encodeComponent(platform);
    final encodedRaw = base64Url
        .encode(utf8.encode(rawId))
        .replaceAll('=', '');
    return '$scriptPrefix$encodedPlatform::$encodedRaw';
  }

  static SongIdentity? tryParse(String id) {
    if (!id.startsWith(scriptPrefix)) return null;
    final rest = id.substring(scriptPrefix.length);
    final sep = rest.indexOf('::');
    if (sep <= 0) return null;
    final platform = Uri.decodeComponent(rest.substring(0, sep));
    var raw = rest.substring(sep + 2);
    while (raw.length % 4 != 0) {
      raw += '=';
    }
    try {
      return SongIdentity(
        platform: platform,
        rawId: utf8.decode(base64Url.decode(raw)),
        name: '',
        singer: '',
        album: '',
        duration: Duration.zero,
      );
    } catch (_) {
      return null;
    }
  }

  factory SongIdentity.fromSong(Song song) {
    final parsed = tryParse(song.id);
    if (parsed != null) {
      return SongIdentity(
        platform: song.platform ?? parsed.platform,
        rawId: song.sourceId ?? parsed.rawId,
        name: song.title,
        singer: song.artist,
        album: song.album,
        duration: song.duration,
      );
    }
    return SongIdentity(
      platform: song.platform ?? song.effectivePlatform,
      rawId: song.sourceId ?? song.id,
      name: song.title,
      singer: song.artist,
      album: song.album,
      duration: song.duration,
    );
  }

  /// 落雪 `songInfo` 结构（同时兼容历史脚本的字段名）。
  Map<String, dynamic> toScriptInfo([String? sourceId]) => {
        'name': name,
        'singer': singer,
        'albumName': album,
        'album': album,
        'duration': duration.inSeconds,
        'interval': duration.inSeconds,
        'source': sourceId ?? platform,
        'hash': rawId,
        'id': rawId,
        'songmid': rawId,
      };
}

extension SongSourceX on Song {
  bool get isScriptSong => effectivePlatform != 'kugou';

  String get effectivePlatform {
    final explicit = platform;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final parsed = SongIdentity.tryParse(id);
    if (parsed != null) return parsed.platform;
    return 'kugou';
  }

  String get scriptId {
    final parsed = SongIdentity.tryParse(id);
    return parsed?.platform ?? effectivePlatform;
  }

  String get rawSourceId {
    final parsed = SongIdentity.tryParse(id);
    return sourceId ?? parsed?.rawId ?? id;
  }

  String get matchText => '${title.trim()}|${artist.trim()}|${album.trim()}';
}
