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
  bool _lxMode = false;
  Map<String, dynamic> _lxSources = const {};
  SourceHealth _last = SourceHealth.unknown();
  Future<void>? _readyFuture;

  /// 连续取链失败计数，达到阈值后重新探测能力（脚本可能延迟注册函数 / 恢复）。
  int _urlFailStreak = 0;
  bool _reprobing = false;

  /// 单次取链总时间预算：多级降档共享，超过即停止继续降档，
  /// 保证整条降档链总耗时落在上层 resolve 超时之内，不会让上层先行超时悬挂。
  static const Duration _urlBudget = Duration(seconds: 22);

  /// 是否为落雪（LX）自定义音源。
  bool get isLx => _lxMode;

  /// 引擎是否已加载并完成能力探测。
  ///
  /// 探测前 [capabilities] 只能看到 manifest 声明，无法区分落雪源，
  /// 目录请求不能据此路由到脚本。
  bool get isReady => _engine != null;

  /// 脚本是否提供酷狗平台（kg）的取链能力。
  bool get supportsKugouSongs => !_lxMode || _lxSources.containsKey('kg');

  /// 落雪音源声明的平台名（用于展示）。
  List<String> get lxSourceNames {
    final names = <String>[];
    _lxSources.forEach((key, value) {
      if (value is Map) {
        final name = (value['name'] ?? key).toString();
        names.add(name.isEmpty ? key : name);
      } else {
        names.add(key);
      }
    });
    return names;
  }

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
  AudioQuality get maxSupportedQuality {
    if (_lxMode) {
      var best = AudioQuality.standard;
      for (final key in _lxSources.keys) {
        for (final code in _lxSourceQualitys(key)) {
          final quality = audioQualityFromScript(code);
          if (quality != null && quality.rank > best.rank) best = quality;
        }
      }
      return best;
    }
    return manifest.maxQuality;
  }

  @override
  Stream<SourceHealth> get health => _health.stream;

  SourceHealth get lastHealth => _last;

  Future<void> prepare() async {
    _code = await _repository.readCode(manifest.id);
  }

  // 仅用于纯 Dart 单测（不依赖引擎/插件）暴露的内部逻辑，逻辑本身不在此处分支。
  @visibleForTesting
  static List<String> legacyQualityCodesForTest(String requested) =>
      _legacyQualityCodes(requested);

  @visibleForTesting
  List<String> lxCandidateQualitiesForTest(AudioQuality want, String key) =>
      _lxCandidateQualities(want, key);

  @visibleForTesting
  String lxQualityForTest(AudioQuality want, String key) =>
      _lxQuality(want, key);

  @visibleForTesting
  void applyProbeForTest(Map<String, dynamic> probe) => _applyProbe(probe);

  @visibleForTesting
  bool get isLxForTest => _lxMode;

  @visibleForTesting
  Set<Cap> get runtimeCapsForTest => _runtimeCaps;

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
      await engine.eval(code, name: '${manifest.id}.js');
      var probe = await engine.probe();
      // 落雪脚本可能在异步初始化之后才 send(inited)。历史脚本首轮探测就能
      // 看到函数，直接跳过等待；两者都没有时最多给脚本 1 秒完成初始化。
      if (!_probeHasLxSources(probe) && !_probeHasFunctions(probe)) {
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          probe = await engine.probe();
          if (_probeHasLxSources(probe) || _probeHasFunctions(probe)) break;
        }
      }
      _applyProbe(probe);
      _engine = engine;
      _emit(SourceHealth.healthy('脚本已加载'));
    } catch (e) {
      await engine.dispose();
      _emit(SourceHealth.down(e.toString()));
      rethrow;
    }
  }

  /// 确保引擎已启动并完成探测（并发去重，失败可重试）。
  ///
  /// 上层路由（是否落雪源、是否支持酷狗取链）依赖探测结果，所以必须在
  /// 「判断能力/取链/歌词/封面」之前调用，否则首次调用会误走历史脚本分支。
  Future<void> ensureReady() {
    if (_engine != null) return Future<void>.value();
    final pending = _readyFuture;
    if (pending != null) return pending;
    final future = _ensureEngine().whenComplete(() {
      if (_engine == null) _readyFuture = null;
    });
    _readyFuture = future;
    return future;
  }

  bool _probeHasLxSources(Map<String, dynamic> probe) {
    final lx = probe['lx'];
    return lx is Map && lx['sources'] is Map && (lx['sources'] as Map).isNotEmpty;
  }

  bool _probeHasFunctions(Map<String, dynamic> probe) =>
      (probe['functions'] as List? ?? const []).isNotEmpty;

  void _applyProbe(Map<String, dynamic> probe) {
    final lx = probe['lx'];
    if (lx is Map && lx['sources'] is Map) {
      final sources = Map<String, dynamic>.from(lx['sources'] as Map);
      if (sources.isNotEmpty) {
        _lxMode = true;
        _lxSources = sources;
        _runtimeCaps = _capsFromLxSources(sources);
        return;
      }
    }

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

  /// 落雪源只提供取链/歌词/封面三类能力，不含目录能力。
  Set<Cap> _capsFromLxSources(Map<String, dynamic> sources) {
    final caps = <Cap>{};
    for (final value in sources.values) {
      if (value is! Map) continue;
      final actions = (value['actions'] as List? ?? const [])
          .map((e) => e.toString())
          .toSet();
      if (actions.contains('musicUrl')) caps.add(Cap.songUrl);
      if (actions.contains('lyric')) caps.add(Cap.lyric);
      if (actions.contains('pic')) caps.add(Cap.cover);
    }
    return caps;
  }

  void _emit(SourceHealth health) {
    _last = health;
    if (!_health.isClosed) _health.add(health);
  }

  Future<dynamic> _invoke(String name, List<Object?> args) async {
    await ensureReady();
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

  /// 最近一次取链失败时脚本抛出的原始错误文案（供上层以副标题形式展示）。
  String? _lastUrlError;
  String? get lastUrlError => _lastUrlError;

  @override
  Future<ResolvedUrl?> getSongUrl(Song song, AudioQuality want) async {
    await ensureReady();
    if (_lxMode) return _lxGetSongUrl(song, want);
    _lastUrlError = null;
    final info = SongIdentity.fromSong(song).toScriptInfo(_scriptSource);
    // 同脚本内逐级降档：flac24bit→flac→320→128，拿不到再交给上层跨源回落。
    final budget = Stopwatch()..start();
    for (final code in _legacyQualityCodes(want.scriptQuality)) {
      if (budget.elapsed > _urlBudget) break;
      dynamic raw;
      try {
        raw = await _invokeAny(
          const ['getMusicUrl', 'musicUrl'],
          [info, code],
        );
      } on SourceException catch (e) {
        _lastUrlError = e.message;
        if (_isTooManyRequests(e)) rethrow;
        continue;
      }
      final resolved = _urlFromLegacyRaw(raw, code);
      if (resolved != null && resolved.url.isNotEmpty) {
        _urlFailStreak = 0;
        _lastUrlError = null;
        return resolved;
      }
    }
    await _onUrlFailure();
    return null;
  }

  /// 历史脚本音质代号，从所选往上对齐后逐级向下。
  static List<String> _legacyQualityCodes(String requested) {
    const order = ['128', '320', 'flac', 'flac24bit'];
    final index = order.indexOf(requested);
    if (index < 0) return [requested];
    return order.sublist(0, index + 1).reversed.toList();
  }

  ResolvedUrl? _urlFromLegacyRaw(dynamic raw, String code) {
    if (raw == null) return null;
    if (raw is String) {
      return raw.isEmpty
          ? null
          : ResolvedUrl.fromCode(url: raw, code: code);
    }
    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      final url = _str(map['url'] ?? map['play_url'] ?? map['data']);
      if (url.isEmpty) return null;
      final actual = _str(map['quality'] ?? map['type']);
      return ResolvedUrl.fromCode(
        url: url,
        code: actual.isEmpty ? code : actual,
        isTrial: map['isTrial'] == true,
        headers: _stringMap(map['headers']),
      );
    }
    return null;
  }

  @override
  Future<String?> getLyric(Song song) async {
    await ensureReady();
    if (_lxMode) {
      final key = _lxSourceKey(song);
      if (key == null || !_lxSources.containsKey(key)) return null;
      final raw = await _lxInvoke('lyric', key, song);
      return _lxText(raw, const ['lyric', 'lrc', 'content', 'lxlyric']);
    }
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
    await ensureReady();
    if (_lxMode) {
      final key = _lxSourceKey(song);
      if (key == null || !_lxSources.containsKey(key)) return null;
      final raw = await _lxInvoke('pic', key, song);
      return _lxText(raw, const ['url', 'pic', 'cover', 'img']);
    }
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

  // ==================== 落雪（LX）音源 ====================

  static const Map<String, String> _lxQualityCodes = {
    '128': '128k',
    '320': '320k',
    'flac': 'flac',
    'flac24bit': 'flac24bit',
  };

  /// 落雪平台代号：kg/kw/tx/wy/mg/local。
  String? _lxSourceKey(Song song) {
    final platform = song.effectivePlatform;
    switch (platform) {
      case 'kugou':
        return 'kg';
      case 'kuwo':
        return 'kw';
      case 'qq':
      case 'tencent':
        return 'tx';
      case 'netease':
        return 'wy';
      case 'migu':
        return 'mg';
    }
    if (platform == manifest.id) return 'local';
    return platform.isEmpty ? null : platform;
  }

  Future<ResolvedUrl?> _lxGetSongUrl(Song song, AudioQuality want) async {
    _lastUrlError = null;
    final key = _lxSourceKey(song);
    if (key == null || !_lxSources.containsKey(key)) return null;
    // 在该源声明的音质内，从所选逐级向下尝试（flac24bit→flac→320k→128k）。
    final budget = Stopwatch()..start();
    for (final quality in _lxCandidateQualities(want, key)) {
      if (budget.elapsed > _urlBudget) break;
      dynamic raw;
      try {
        raw = await _lxInvoke('musicUrl', key, song, quality: quality);
      } on SourceException catch (e) {
        _lastUrlError = e.message;
        if (_isTooManyRequests(e)) rethrow;
        continue;
      }
      final resolved = _lxUrlFromRaw(raw, quality);
      if (resolved != null && resolved.url.isNotEmpty) {
        _urlFailStreak = 0;
        _lastUrlError = null;
        return resolved;
      }
    }
    await _onUrlFailure();
    return null;
  }

  /// 落雪降档候选：从 _lxQuality 选出的可用档位起，按可用集合向下排。
  List<String> _lxCandidateQualities(AudioQuality want, String key) {
    final requested = _lxQuality(want, key);
    final available = _lxSourceQualitys(key);
    const order = ['128k', '320k', 'flac', 'flac24bit'];
    final index = order.indexOf(requested);
    if (available.isEmpty || index < 0) return [requested];
    final result = <String>[];
    for (var i = index; i >= 0; i--) {
      if (available.contains(order[i])) result.add(order[i]);
    }
    return result.isEmpty ? [requested] : result;
  }

  ResolvedUrl? _lxUrlFromRaw(dynamic raw, String quality) {
    if (raw == null) return null;
    if (raw is String) {
      final url = raw.trim();
      return url.isEmpty ? null : ResolvedUrl.fromCode(url: url, code: quality);
    }
    if (raw is Map) {
      final map = Map<String, dynamic>.from(raw);
      final url = _str(map['url'] ?? map['data'] ?? map['play_url']);
      if (url.isEmpty) return null;
      final code = _str(map['quality'] ?? map['type']);
      return ResolvedUrl.fromCode(
        url: url,
        code: code.isEmpty ? quality : code,
        isTrial: map['isTrial'] == true,
        headers: _stringMap(map['headers']),
      );
    }
    return null;
  }

  static bool _isTooManyRequests(Object e) {
    final text = e.toString().toLowerCase();
    return text.contains('429') ||
        text.contains('toomanyrequests') ||
        text.contains('too many requests') ||
        text.contains('请求过于频繁') ||
        text.contains('rate limit');
  }

  /// 取链失败累计：连续失败达到阈值时重新探测能力并刷新，给脚本恢复机会。
  Future<void> _onUrlFailure() async {
    _urlFailStreak++;
    if (_urlFailStreak < 3 || _reprobing) return;
    final engine = _engine;
    if (engine == null) return;
    _reprobing = true;
    try {
      final probe = await engine.probe();
      _lxMode = false;
      _lxSources = const {};
      _applyProbe(probe);
      _urlFailStreak = 0;
      debugPrint('[ScriptSource] 连续取链失败后重新探测能力完成');
    } catch (e) {
      debugPrint('[ScriptSource] 重新探测失败: $e');
    } finally {
      _reprobing = false;
    }
  }

  Future<dynamic> _lxInvoke(
    String action,
    String sourceKey,
    Song song, {
    String? quality,
  }) async {
    await ensureReady();
    final info = SongIdentity.fromSong(song).toScriptInfo(manifest.id);
    info['source'] = sourceKey;
    // 落雪各平台源常按专辑/文件 id 取封面与歌词，有则一并带上。
    if (song.albumId != null) info['albumId'] = song.albumId;
    if (song.albumAudioId != null) info['albumAudioId'] = song.albumAudioId;
    if (song.fileId != null) info['fileId'] = song.fileId;
    if (song.artistId != null) info['artistId'] = song.artistId;
    // QQ 源的取封面/歌词地址使用 albumMid，内置目录把它存在 albumId 里。
    if (sourceKey == 'tx' && song.albumId != null) {
      info['albumMid'] = song.albumId;
    }
    // 咪咕源按 copyrightId 定位歌曲，内置目录的原始 id 就是它。
    if (sourceKey == 'mg') {
      info['copyrightId'] = info['hash'];
      info['songId'] = info['hash'];
    }
    try {
      final result = await _engine!.lxInvoke(
        action: action,
        source: sourceKey,
        musicInfo: info,
        quality: quality,
      );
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

  String _lxQuality(AudioQuality want, String key) {
    final requested = _lxQualityCodes[want.scriptQuality] ?? '128k';
    final available = _lxSourceQualitys(key);
    if (available.isEmpty || available.contains(requested)) return requested;
    const order = ['128k', '320k', 'flac', 'flac24bit'];
    final index = order.indexOf(requested);
    for (var i = index < 0 ? order.length - 1 : index; i >= 0; i--) {
      if (available.contains(order[i])) return order[i];
    }
    return available.first;
  }

  List<String> _lxSourceQualitys(String key) {
    final entry = _lxSources[key];
    if (entry is! Map) return const [];
    final qualitys = entry['qualitys'];
    if (qualitys is List) return qualitys.map((e) => e.toString()).toList();
    return const [];
  }

  String? _lxText(dynamic raw, List<String> keys) {
    if (raw is String) return raw.isEmpty ? null : raw;
    if (raw is Map) {
      for (final key in keys) {
        final value = raw[key];
        if (value is String && value.isNotEmpty) return value;
      }
    }
    return null;
  }

  /// 音源自检：落雪源只校验加载与声明能力，历史脚本仍走搜索测试。
  Future<ScriptTestResult> selfTest({String keyword = '周杰伦'}) async {
    final clock = Stopwatch()..start();
    try {
      await ensureReady();
      if (_lxMode) {
        final names = lxSourceNames;
        final label = names.isEmpty ? '未知平台' : names.join('、');
        return ScriptTestResult(
          ok: true,
          message: '落雪音源加载成功（$label），能力：${_capLabel()}',
          elapsed: clock.elapsed,
          sampleCount: _lxSources.length,
        );
      }
      final songs = await search(keyword);
      return ScriptTestResult(
        ok: true,
        message: songs.isEmpty
            ? '脚本已加载，搜索「$keyword」无结果'
            : '脚本正常，搜索「$keyword」返回 ${songs.length} 首',
        elapsed: clock.elapsed,
        sampleCount: songs.length,
      );
    } catch (e) {
      return ScriptTestResult(
        ok: false,
        message: e.toString(),
        elapsed: clock.elapsed,
      );
    }
  }

  String _capLabel() {
    const labels = <Cap, String>{
      Cap.search: '搜索',
      Cap.songUrl: '播放链接',
      Cap.lyric: '歌词',
      Cap.cover: '封面',
      Cap.rankList: '排行榜',
      Cap.featured: '精选歌单',
      Cap.dailyPublic: '每日推荐',
      Cap.playlistDetail: '歌单详情',
    };
    final caps = capabilities;
    final names = labels.entries
        .where((entry) => caps.contains(entry.key))
        .map((entry) => entry.value)
        .toList();
    return names.isEmpty ? '无' : names.join('、');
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
    _readyFuture = null;
    if (!_health.isClosed) {
      await _health.close();
    }
  }
}
