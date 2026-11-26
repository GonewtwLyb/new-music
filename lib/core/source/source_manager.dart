import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/song.dart';
import '../../data/repositories/settings_repository.dart';
import '../../services/kugou_server.dart';
import '../../sources/kugou/kugou_source.dart';
import '../../sources/script/script_models.dart';
import '../../sources/script/script_repository.dart';
import '../../sources/script/script_source.dart';
import 'music_source.dart';
import 'quality_map.dart';
import 'song_identity.dart';
import 'source_capabilities.dart';
import 'source_mode.dart';

/// 音源总入口。
///
/// 上层只通过本类拿当前 [MusicSource]；PlayerProvider 只在“取链咽喉点”
/// 调 [resolveSongUrl]，不直接碰 KugouApiClient 或脚本引擎。
class SourceManager extends ChangeNotifier {
  SourceManager._();

  static final SourceManager instance = SourceManager._();

  final SettingsRepository _settings = SettingsRepository();
  final ScriptRepository _scriptRepository = ScriptRepository();

  SourceMode _mode = SourceMode.kugou;
  bool _fallbackEnabled = true;
  bool _initialized = false;
  Future<void>? _initFuture;

  KugouSource? _kugou;
  ScriptSource? _script;
  ScriptManifest? _activeScript;
  List<ScriptManifest> _scripts = const [];

  final StreamController<SourceHealth> _healthController =
      StreamController<SourceHealth>.broadcast();
  StreamSubscription<SourceHealth>? _healthSub;
  SourceHealth _lastHealth = SourceHealth.unknown();

  final Map<String, List<Song>> _favorites = {};
  final Map<String, Song> _songCache = {};

  SourceMode get mode => _mode;
  bool get isScriptMode => _mode == SourceMode.script;
  bool get fallbackEnabled => _fallbackEnabled;
  List<ScriptManifest> get scripts => List.unmodifiable(_scripts);
  ScriptManifest? get activeScript => _activeScript;
  SourceHealth get lastHealth => _lastHealth;
  Stream<SourceHealth> get health => _healthController.stream;

  KugouSource get kugou => _kugou ??= KugouSource();

  MusicSource get current {
    if (_mode == SourceMode.script && _script != null) return _script!;
    return kugou;
  }

  Set<Cap> get capabilities {
    if (_mode == SourceMode.script) {
      return _script?.capabilities ?? const <Cap>{};
    }
    return current.capabilities;
  }

  AudioQuality get maxSupportedQuality => current.maxSupportedQuality;

  Future<void> ensureInitialized() {
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _initialize();
  }

  Future<void> _initialize() async {
    try {
      _mode = SourceMode.fromName(await _settings.getSourceMode());
      _fallbackEnabled = await _settings.getScriptFallbackToKugou();
      await _loadFavorites();
      await refreshScripts();
      await _loadActiveScript();
      _bindHealth();
      _initialized = true;
      notifyListeners();
    } catch (e) {
      _initFuture = null;
      debugPrint('[SourceManager] 初始化失败: $e');
      rethrow;
    }
  }

  Future<void> setMode(SourceMode mode) async {
    await ensureInitialized();
    if (_mode == mode) return;
    _mode = mode;
    await _settings.setSourceMode(mode.name);
    _bindHealth();
    notifyListeners();
  }

  Future<void> setFallbackEnabled(bool value) async {
    _fallbackEnabled = value;
    await _settings.setScriptFallbackToKugou(value);
    notifyListeners();
  }

  Future<void> refreshScripts() async {
    try {
      _scripts = await _scriptRepository.listScripts();
    } catch (e) {
      debugPrint('[SourceManager] 读取脚本列表失败: $e');
      _scripts = const [];
    }
  }

  Future<void> _loadActiveScript() async {
    await _script?.dispose();
    _script = null;
    _activeScript = null;

    final activeId = await _settings.getActiveScriptId();
    ScriptManifest? manifest;
    if (activeId != null && activeId.isNotEmpty) {
      manifest = _scripts.where((s) => s.id == activeId).firstOrNull;
    }
    manifest ??= _scripts.where((s) => s.enabled).firstOrNull;

    if (manifest == null) return;

    final source = ScriptSource(
      manifest: manifest,
      repository: _scriptRepository,
    );
    try {
      await source.prepare();
    } catch (e) {
      debugPrint('[SourceManager] 脚本文件不可用: $e');
      await source.dispose();
      return;
    }
    _script = source;
    _activeScript = manifest;
    await _settings.setActiveScriptId(manifest.id);
  }

  Future<ScriptManifest?> activateScript(String id) async {
    await ensureInitialized();
    final manifest = _scripts.where((s) => s.id == id).firstOrNull;
    if (manifest == null) return null;

    await _script?.dispose();
    final source = ScriptSource(
      manifest: manifest,
      repository: _scriptRepository,
    );
    await source.prepare();

    _script = source;
    _activeScript = manifest;
    _mode = SourceMode.script;
    await _settings.setActiveScriptId(id);
    await _settings.setSourceMode(SourceMode.script.name);
    _bindHealth();
    notifyListeners();
    return manifest;
  }

  Future<ScriptManifest?> importScript({
    required String code,
    required String fileName,
  }) async {
    await ensureInitialized();
    final manifest = await _scriptRepository.importScript(
      code: code,
      fileName: fileName,
    );
    await refreshScripts();
    if (_activeScript == null) {
      await activateScript(manifest.id);
    } else {
      notifyListeners();
    }
    return manifest;
  }

  Future<ScriptManifest?> importScriptFromFile() async {
    final manifest = await _scriptRepository.importFromPicker();
    if (manifest == null) return null;
    await refreshScripts();
    notifyListeners();
    return manifest;
  }

  Future<void> deleteScript(String id) async {
    await _scriptRepository.deleteScript(id);
    if (_activeScript?.id == id) {
      _activeScript = null;
      await _script?.dispose();
      _script = null;
      await _settings.setActiveScriptId('');
      _mode = SourceMode.kugou;
      await _settings.setSourceMode(SourceMode.kugou.name);
      _bindHealth();
    }
    await refreshScripts();
    notifyListeners();
  }

  Future<void> setScriptEnabled(String id, bool enabled) async {
    await _scriptRepository.setEnabled(id, enabled);
    await refreshScripts();
    notifyListeners();
  }

  Future<ScriptTestResult> testScript(
    String id, {
    String keyword = '周杰伦',
  }) async {
    final manifest = _scripts.where((s) => s.id == id).firstOrNull;
    if (manifest == null) {
      return const ScriptTestResult(ok: false, message: '脚本不存在');
    }
    final source = ScriptSource(
      manifest: manifest,
      repository: _scriptRepository,
    );
    final clock = Stopwatch()..start();
    try {
      await source.prepare();
      final songs = await source.search(keyword).timeout(
            const Duration(seconds: 20),
          );
      return ScriptTestResult(
        ok: true,
        message: songs.isEmpty
            ? '连接成功，但关键词「$keyword」没有结果'
            : '连接成功，返回 ${songs.length} 首',
        elapsed: clock.elapsed,
        sampleCount: songs.length,
      );
    } catch (e) {
      return ScriptTestResult(
        ok: false,
        message: e.toString(),
        elapsed: clock.elapsed,
      );
    } finally {
      await source.dispose();
    }
  }

  MusicSource _sourceFor(Song song) {
    final platform = song.effectivePlatform;
    if (platform == 'kugou') return kugou;
    final script = _script;
    if (script != null && platform == script.id) return script;
    return current;
  }

  bool requiresKugouBackend(Song song) =>
      _sourceFor(song).mode == SourceMode.kugou;

  bool isScriptSong(Song song) => _sourceFor(song).mode == SourceMode.script;

  /// 播放取链唯一咽喉点。
  ///
  /// - 酷狗歌曲始终走酷狗实现，换源模式不影响历史/酷狗队列；
  /// - 脚本歌曲先脚本，失败后按开关回落酷狗“同名搜索 + 最佳匹配”；
  /// - 不做二级 URL 缓存：酷狗自己有缓存，脚本直链有时效。
  ///   `useCache` 仅为兼容旧调用保留。
  Future<ResolvedUrl?> resolveSongUrl(
    Song song,
    AudioQuality want, {
    bool useCache = true,
  }) async {
    await ensureInitialized();
    _rememberSong(song);

    final source = _sourceFor(song);
    final clamped = clampQuality(want, source.maxSupportedQuality);

    ResolvedUrl? resolved;
    try {
      resolved = await source.getSongUrl(song, clamped);
    } catch (e) {
      debugPrint('[SourceManager] ${source.id} 取链失败: $e');
    }

    if ((resolved == null || resolved.url.isEmpty) &&
        source.mode == SourceMode.script &&
        _fallbackEnabled) {
      // 回落酷狗需要本地 API 服务；这里按需启动，不在启动期拉起 Rust。
      try {
        await KugouApiServer.start().timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint('[SourceManager] 回落前启动酷狗服务失败: $e');
      }
      final matched = await kugou.matchSong(song);
      if (matched != null) {
        final fallback = await kugou.getSongUrl(matched, clamped);
        if (fallback != null && fallback.url.isNotEmpty) {
          resolved = ResolvedUrl(
            url: fallback.url,
            actual: fallback.actual,
            actualCode: fallback.actualCode,
            isTrial: fallback.isTrial,
            fromFallback: true,
            headers: fallback.headers,
          );
        }
      }
    }

    return resolved;
  }

  Future<List<Song>> search(String keyword, {int page = 1}) async {
    await ensureInitialized();
    if (_mode == SourceMode.script && _script == null) return const [];
    final songs = await current.search(keyword, page: page);
    for (final song in songs) {
      _rememberSong(song);
    }
    return songs;
  }

  void _rememberSong(Song song) {
    _songCache[song.id] = song;
    if (_songCache.length > 200) {
      _songCache.remove(_songCache.keys.first);
    }
  }

  Future<String?> getCover(Song song) async {
    await ensureInitialized();
    return _sourceFor(song).getCover(song);
  }

  Future<String?> getLyric(Song song) async {
    await ensureInitialized();
    return _sourceFor(song).getLyric(song);
  }

  /// KugouProvider 歌词入口的脚本桥：只处理 `script::` 前缀的 id。
  Future<String?> getScriptLyric(String songId, {String? songName}) async {
    final identity = SongIdentity.tryParse(songId);
    if (identity == null) return null;
    final script = _script;
    if (script == null || script.id != identity.platform) return null;
    final song = _songCache[songId] ??
        Song(
          id: songId,
          title: songName ?? identity.name,
          artist: identity.singer,
          album: identity.album,
          duration: identity.duration,
          isOnline: true,
          platform: identity.platform,
          source: 'script',
          sourceId: identity.rawId,
        );
    try {
      return await script.getLyric(song);
    } catch (e) {
      debugPrint('[SourceManager] 脚本歌词失败，交由酷狗兜底: $e');
      return null;
    }
  }

  Future<List<Rank>?> getRankList() async {
    await ensureInitialized();
    if (_mode == SourceMode.script && _script == null) return null;
    return current.getRankList();
  }

  Future<List<PlaylistCard>?> getFeaturedPlaylists({int page = 1}) async {
    await ensureInitialized();
    if (_mode == SourceMode.script && _script == null) return null;
    return current.getFeaturedPlaylists(page: page);
  }

  Future<List<PlaylistCard>?> getDailyRecommend() async {
    await ensureInitialized();
    if (_mode == SourceMode.script && _script == null) return null;
    final cards = await current.getDailyRecommend();
    if (cards != null) {
      for (final card in cards) {
        for (final song in card.songs) {
          _rememberSong(song);
        }
      }
    }
    return cards;
  }

  Future<List<Song>?> getPlaylist(PlaylistRef ref) async {
    await ensureInitialized();
    if (_mode == SourceMode.script && _script == null) return null;
    final songs = await current.getPlaylist(ref);
    if (songs != null) {
      for (final song in songs) {
        _rememberSong(song);
      }
    }
    return songs;
  }

  // ==================== 本地收藏（按 platform 分键） ====================

  static const String _favoritePrefix = 'source_favorites_';

  Future<void> _loadFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    _favorites.clear();
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(_favoritePrefix)) continue;
      final platform = key.substring(_favoritePrefix.length);
      final raw = prefs.getStringList(key) ?? const [];
      final songs = <Song>[];
      for (final item in raw) {
        try {
          final json = jsonDecode(item);
          if (json is Map<String, dynamic>) {
            songs.add(Song.fromJson(json));
          }
        } catch (_) {}
      }
      _favorites[platform] = songs;
    }
  }

  List<Song> get favoriteSongs =>
      _favorites.values.expand((list) => list).toList();

  bool isFavorite(Song song) {
    return _favorites[song.effectivePlatform]
            ?.any((item) => item.id == song.id) ??
        false;
  }

  Future<void> toggleFavorite(Song song) async {
    final platform = song.effectivePlatform;
    final list = _favorites.putIfAbsent(platform, () => <Song>[]);
    final exists = list.any((item) => item.id == song.id);
    if (exists) {
      list.removeWhere((item) => item.id == song.id);
    } else {
      list.insert(0, song);
      if (list.length > 500) list.removeRange(500, list.length);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      '$_favoritePrefix$platform',
      list.map((item) => jsonEncode(item.toJson())).toList(),
    );
    notifyListeners();
  }

  // ==================== 健康流 ====================

  void _bindHealth() {
    _healthSub?.cancel();
    _healthSub = current.health.listen((health) {
      _lastHealth = health;
      if (!_healthController.isClosed) {
        _healthController.add(health);
      }
    });
  }

  @override
  void dispose() {
    _healthSub?.cancel();
    _script?.dispose();
    _healthController.close();
    super.dispose();
  }
}
