import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../core/source/music_source.dart';
import '../../core/source/quality_map.dart';
import '../../core/source/song_identity.dart';
import '../../core/source/source_capabilities.dart';
import '../../core/source/source_mode.dart';
import '../../data/models/song.dart';
import 'engine/js_engine.dart';
import 'engine/user_api.dart';
import 'script_models.dart';
import 'script_repository.dart';

/// JS 音源实现。
class ScriptSource implements MusicSource {
  ScriptSource({
    required this.manifest,
    required ScriptRepository repository,
  }) : _repository = repository;

  final ScriptManifest manifest;
  final ScriptRepository _repository;

  final StreamController<SourceHealth> _health =
      StreamController<SourceHealth>.broadcast();

  JsEngine? _engine;
  String? _code;
  Set<Cap> _runtimeCaps = {};
  SourceHealth _last = SourceHealth.unknown();

  @override
  String get id => manifest.id;

  @override
  String get displayName => manifest.name;

  @override
  SourceMode get mode => SourceMode.script;

  @override
  Set<Cap> get capabilities =>
      _runtimeCaps.isNotEmpty ? _runtimeCaps : manifest.capabilities;

  @override
  AudioQuality get maxSupportedQuality => manifest.maxQuality;

  @override
  Stream<SourceHealth> get health => _health.stream;

  SourceHealth get lastHealth => _last;

  Future<void> prepare() async {
    _code = await _repository.readCode(manifest.id);
  }

  Future<void> _ensureEngine() async {
    if (_engine != null) return;
    final code = _code ?? await _repository.readCode(manifest.id);
    _code = code;

    final engine = JsEngine(
      bridge: UserApiBridge(
        onShowMessage: (message) {
          debugPrint('[音源:${manifest.name}] $message');
        },
      ),
    );

    try {
      await engine.start();
      await engine.eval(code, sourceUrl: '${manifest.id}.js');
      final probe = await engine.probe();
      _applyProbe(probe);
      _engine = engine;
      _emit(SourceHealth.healthy('脚本已加载'));
    } catch (e) {
      await engine.dispose();
      _emit(SourceHealth.down(e.toString()));
      rethrow;
    }
  }

  void _applyProbe(Map<String, dynamic> probe) {
    final functions = (probe['functions'] as List? ?? const [])
        .map((e) => e.toString())
        .toSet();
    if (functions.isEmpty) return;

    final caps = <Cap>{};
    if (functions.contains('search')) caps.add(Cap.search);
    if (functions.contains('getMusicUrl') || functions.contains('musicUrl')) {
      caps.add(Cap.songUrl);
    }
    if (functions.contains('getMusicLyric') || functions.contains('lyric')) {
      caps.add(Cap.lyric);
    }
    if (functions.contains('getCover') || functions.contains('pic')) {
      caps.add(Cap.cover);
    }
    if (functions.contains('getRank') || functions.contains('getRankList')) {
      caps.add(Cap.rankList);
    }
    if (functions.contains('getFeatured') ||
        functions.contains('getFeaturedPlaylists')) {
      caps.add(Cap.featured);
    }
    if (functions.contains('getRecommend') ||
        functions.contains('getDailyRecommend')) {
      caps.add(Cap.dailyPublic);
    }
    if (functions.contains('getPlaylist')) caps.add(Cap.playlistDetail);
    if (caps.isNotEmpty) _runtimeCaps = caps;
  }

  void _emit(SourceHealth health) {
    _last = health;
    if (!_health.isClosed) _health.add(health);
  }

  Future<dynamic> _invoke(String name, List<Object?> args) async {
    await _ensureEngine();
    try {
      final result = await _engine!.invoke(name, args);
      _emit(SourceHealth.healthy('${manifest.name} 正常'));
      return result;
    } on TimeoutException {
      _emit(SourceHealth.degraded('${manifest.name} 调用超时'));
      rethrow;
    } catch (e) {
      _emit(SourceHealth.down(e.toString()));
      if (e is SourceException) rethrow;
      throw SourceException(e.toString());
    }
  }

  Future<dynamic> _invokeAny(
    List<String> names,
    List<Object?> args,
  ) async {
    SourceException? last;
    for (final name in names) {
      try {
        return await _invoke(name, args);
      } on SourceException catch (e) {
        last = e;
        if (!e.message.contains('未实现')) rethrow;
      }
    }
    throw last ?? const SourceException('脚本未实现该能力');
  }

  String get _scriptSource => manifest.id;

  @override
  Future<List<Song>> search(String keyword, {int page = 1}) async {
    final raw = await _invoke('search', [keyword, page]);
    final list = _asList(raw);
    return list
        .whereType<Map>()
        .map((item) => _songFromMap(Map<String, dynamic>.from(item)))
        .whereType<Song>()
        .toList();
  }

  @override
  Future<ResolvedUrl?> getSongUrl(Song song, AudioQuality want) async {
    final info = SongIdentity.fromSong(song).toScriptInfo(_scriptSource);
    final raw = await _invokeAny(
      const ['getMusicUrl', 'musicUrl'],
      [info, want.scriptQuality],
    );
    if (raw == null) return null;
    if (raw is String) {
      return raw.isEmpty
          ? null
          : ResolvedUrl.fromCode(url: raw, code: want.scriptQuality);
    }
    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      final url = _str(map['url'] ?? map['play_url'] ?? map['data']);
      if (url.isEmpty) return null;
      final code = _str(map['quality'] ?? map['type']);
      return ResolvedUrl.fromCode(
        url: url,
        code: code.isEmpty ? want.scriptQuality : code,
        isTrial: map['isTrial'] == true,
        headers: _stringMap(map['headers']),
      );
    }
    return null;
  }

  @override
  Future<String?> getLyric(Song song) async {
    final info = SongIdentity.fromSong(song).toScriptInfo(_scriptSource);
    final raw = await _invokeAny(
      const ['getMusicLyric', 'lyric'],
      [info],
    );
    if (raw is String) return raw;
    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      return _strOrNull(
        map['lyric'] ?? map['lrc'] ?? map['content'] ?? map['lxlyric'],
      );
    }
    return null;
  }

  @override
  Future<String?> getCover(Song song) async {
    final info = SongIdentity.fromSong(song).toScriptInfo(_scriptSource);
    final raw = await _invokeAny(
      const ['getCover', 'pic'],
      [info],
    );
    if (raw is String) return raw;
    if (raw is Map) {
      return _strOrNull(raw['url'] ?? raw['pic'] ?? raw['cover']);
    }
    return null;
  }

  @override
  Future<List<Rank>?> getRankList() async {
    final raw = await _invokeAny(
      const ['getRank', 'getRankList'],
      const [],
    );
    final list = _asList(raw);
    if (list.isEmpty) return null;
    return list.whereType<Map>().map((item) {
      final map = Map<String, dynamic>.from(item);
      final id = _str(map['id'] ?? map['rankId'] ?? map['name']);
      return Rank(
        id: id,
        name: _str(map['name'] ?? map['rankName'] ?? id),
        coverUrl: _strOrNull(map['cover'] ?? map['img'] ?? map['pic']),
        songCount: _int(map['songCount'] ?? map['count']),
        updateFrequency: _strOrNull(map['updateFrequency']),
      );
    }).toList();
  }

  @override
  Future<List<PlaylistCard>?> getFeaturedPlaylists({int page = 1}) async {
    final raw = await _invokeAny(
      const ['getFeatured', 'getFeaturedPlaylists'],
      [page],
    );
    final list = _asList(raw);
    if (list.isEmpty) return null;
    return list
        .whereType<Map>()
        .map((item) => _cardFromMap(Map<String, dynamic>.from(item)))
        .toList();
  }

  @override
  Future<List<PlaylistCard>?> getDailyRecommend() async {
    final raw = await _invokeAny(
      const ['getRecommend', 'getDailyRecommend'],
      const [],
    );
    final list = _asList(raw);
    if (list.isEmpty) return null;

    final songs = <Song>[];
    final cards = <PlaylistCard>[];
    for (final item in list) {
      if (item is! Map) continue;
      final map = Map<String, dynamic>.from(item);
      if (_looksLikeSong(map)) {
        final song = _songFromMap(map);
        if (song != null) songs.add(song);
      } else {
        cards.add(_cardFromMap(map));
      }
    }
    if (songs.isNotEmpty) {
      cards.insert(
        0,
        PlaylistCard(
          id: 'script_daily_$id',
          name: '每日推荐',
          songs: songs,
          trackCount: songs.length,
        ),
      );
    }
    return cards;
  }

  @override
  Future<List<Song>?> getPlaylist(PlaylistRef ref) async {
    dynamic raw;
    try {
      raw = await _invoke('getPlaylist', [ref.toJson()]);
    } on SourceException {
      raw = await _invoke('getPlaylist', [ref.id]);
    }
    final list = _asList(raw);
    if (list.isEmpty) return null;
    return list
        .whereType<Map>()
        .map((item) => _songFromMap(Map<String, dynamic>.from(item)))
        .whereType<Song>()
        .toList();
  }

  Song? _songFromMap(Map<String, dynamic> map) {
    final title = _str(map['name'] ?? map['songname'] ?? map['title']);
    if (title.isEmpty) return null;
    final singer = _str(
      map['singer'] ?? map['artist'] ?? map['artists'] ?? map['singerName'],
    );
    final album = _str(map['albumName'] ?? map['album'] ?? map['album_name']);
    final rawId = _str(
      map['hash'] ??
          map['id'] ??
          map['songmid'] ??
          map['songId'] ??
          map['copyrightId'],
    );
    final stableId = rawId.isNotEmpty
        ? rawId
        : sha1.convert('$title|$singer|$album'.codeUnits).toString();

    final songId = SongIdentity.encodeScriptId(manifest.id, stableId);
    final duration = _duration(map['duration'] ?? map['interval']);

    return Song(
      id: songId,
      title: title,
      artist: singer.isEmpty ? '未知歌手' : singer,
      album: album,
      duration: duration,
      isOnline: true,
      artworkUri: _strOrNull(map['img'] ?? map['pic'] ?? map['cover']),
      platform: manifest.id,
      source: 'script',
      sourceId: stableId,
    );
  }

  PlaylistCard _cardFromMap(Map<String, dynamic> map) {
    final id =
        _str(map['id'] ?? map['listId'] ?? map['specialid'] ?? map['name']);
    final name = _str(map['name'] ?? map['title'] ?? id);
    final songs = <Song>[];
    for (final item in _asList(map['songs'] ?? map['tracks'])) {
      if (item is Map) {
        final song = _songFromMap(Map<String, dynamic>.from(item));
        if (song != null) songs.add(song);
      }
    }
    return PlaylistCard(
      id: id,
      name: name,
      coverUrl: _strOrNull(map['cover'] ?? map['img'] ?? map['pic']),
      description: _strOrNull(map['description'] ?? map['intro']),
      creator: _strOrNull(map['creator'] ?? map['author']),
      trackCount: _int(map['songCount'] ?? map['trackCount'] ?? songs.length),
      songs: songs,
    );
  }

  bool _looksLikeSong(Map<String, dynamic> map) {
    return map.containsKey('name') ||
        map.containsKey('songname') ||
        map.containsKey('hash');
  }

  List<dynamic> _asList(dynamic raw) {
    if (raw is List) return raw;
    if (raw is Map) {
      for (final key in const ['songs', 'list', 'data', 'info', 'result']) {
        final value = raw[key];
        if (value is List) return value;
        if (value is Map) {
          final nested = _asList(value);
          if (nested.isNotEmpty) return nested;
        }
      }
    }
    return const [];
  }

  Duration _duration(dynamic raw) {
    if (raw is String && raw.contains(':')) {
      final parts = raw.split(':');
      if (parts.length == 2) {
        final minutes = int.tryParse(parts[0]) ?? 0;
        final seconds = int.tryParse(parts[1]) ?? 0;
        return Duration(minutes: minutes, seconds: seconds);
      }
    }
    final value = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
    if (value <= 0) return Duration.zero;
    return Duration(milliseconds: value > 10000 ? value : value * 1000);
  }

  String _str(dynamic value) => value?.toString().trim() ?? '';

  String? _strOrNull(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  int _int(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  Map<String, String>? _stringMap(dynamic raw) {
    if (raw is! Map) return null;
    final result = <String, String>{};
    raw.forEach((key, value) {
      result[key.toString()] = value.toString();
    });
    return result.isEmpty ? null : result;
  }

  Future<void> dispose() async {
    await _engine?.dispose();
    _engine = null;
    if (!_health.isClosed) {
      await _health.close();
    }
  }
}
