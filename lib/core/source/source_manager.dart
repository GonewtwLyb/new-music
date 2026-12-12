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
import 'script_media_cache_service.dart';
import 'song_identity.dart';
import 'source_capabilities.dart';
import 'source_mode.dart';

/// 脚本取链 URL 的缓存策略（用户在音源设置里选择）。
enum UrlCacheStrategy {
  /// 命中即秒开：进程内内存缓存，无过期；切歌/重播瞬时返回。
  instant,

  /// 短 TTL 内存缓存：超过 [_shortTtl] 视为失效，避免直链 token 过期。
  shortTtl,

  /// 直链持久化：把解析出的取链 URL（含鉴权头）落盘，重启后仍命中。
  /// 注意：只缓存地址本身，不下载音频字节，故非真正"离线缓存音乐"。
  disk;

  static const Duration _shortTtl = Duration(minutes: 10);
  static const Duration ttl = _shortTtl;

  static UrlCacheStrategy fromName(String? name) => UrlCacheStrategy.values
      .firstWhere((s) => s.name == name, orElse: () => UrlCacheStrategy.instant);

  String get label => switch (this) {
        UrlCacheStrategy.instant => '缓存命中即秒开',
        UrlCacheStrategy.shortTtl => '短 TTL 内存缓存',
        UrlCacheStrategy.disk => '直链持久化（重启秒开）',
      };
}

/// 一条已解析的取链结果及其写入时间。
class _CachedUrl {
  final ResolvedUrl url;
  final DateTime storedAt;
  const _CachedUrl(this.url, this.storedAt);
}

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
  bool _showSourceBadge = true;
  bool _initialized = false;
  Future<void>? _initFuture;

  KugouSource? _kugou;
  ScriptSource? _script;
  ScriptManifest? _activeScript;
  List<ScriptManifest> _scripts = const [];
  /// 用户自定义的脚本展示顺序（脚本 id 列表）。
  List<String> _scriptOrder = const [];

  final StreamController<SourceHealth> _healthController =
      StreamController<SourceHealth>.broadcast();
  StreamSubscription<SourceHealth>? _healthSub;
  SourceHealth _lastHealth = SourceHealth.unknown();
  /// 最近 N 条健康事件，供 banner 聚合文案（如“连续降级”“刚恢复”）。
  final List<SourceHealth> _healthHistory = [];
  static const int _healthHistoryCap = 20;

  List<SourceHealth> get healthHistory => List.unmodifiable(_healthHistory);

  final Map<String, List<Song>> _favorites = {};
  /// 收藏落盘串行链：避免快速连点 toggle 时 SharedPreferences 写入交错。
  Future<void> _favoritesChain = Future<void>.value();
  final Map<String, Song> _songCache = {};

  /// 取链 URL 缓存策略（用户选择，默认秒开）。
  UrlCacheStrategy _urlCacheStrategy = UrlCacheStrategy.instant;

  /// 播放队列预取首数（用户可配，默认 3；0 = 关闭预取）。
  int _prefetchCount = 3;
  /// 内存 URL 缓存：key = `${song.id}_${want.value}`。
  final Map<String, _CachedUrl> _urlCache = {};
  /// in-flight 去重：同一首歌同一音质并发取链只发一次。
  final Map<String, Future<ResolvedUrl?>> _urlInFlight = {};

  UrlCacheStrategy get urlCacheStrategy => _urlCacheStrategy;

  /// 播放队列预取首数（用户在音源设置选择，默认 3；0 = 关闭预取）。
  int get prefetchCount => _prefetchCount;

  /// 脚本声明的能力（manifest 顶部注释 / 注册时写入）。
  Set<Cap> get scriptDeclaredCapabilities =>
      _activeScript?.capabilities ?? const {};

  /// 脚本实测的能力（引擎加载后 probe 得到，探测前等同声明）。
  Set<Cap> get scriptProbedCapabilities => _script?.capabilities ?? const {};

  /// 等待脚本引擎就绪并返回实测能力，供导入后能力对比使用。
  Future<Set<Cap>> ensureScriptProbedCapabilities() async {
    await ensureInitialized();
    final script = _script;
    if (script == null) return const {};
    try {
      await script.ensureReady();
    } catch (_) {}
    return script.capabilities;
  }

  Future<void> setUrlCacheStrategy(UrlCacheStrategy strategy) async {
    if (_urlCacheStrategy == strategy) return;
    _urlCacheStrategy = strategy;
    // 切到非磁盘策略时清掉落盘缓存，避免残留误导。
    if (strategy != UrlCacheStrategy.disk) await _clearDiskUrlCache();
    await _settings.setScriptUrlCacheStrategy(strategy.name);
    notifyListeners();
  }

  Future<void> setPrefetchCount(int value) async {
    final clamped = value.clamp(0, 10);
    if (_prefetchCount == clamped) return;
    _prefetchCount = clamped;
    await _settings.setPrefetchCount(clamped);
    notifyListeners();
  }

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

  /// 换源模式下的能力集合。
  ///
  /// 落雪（LX）自定义音源通常只声明取链/歌词/封面，没有搜索、榜单等目录能力；
  /// 但换源模式下酷狗后端仍在运行，搜索/榜单/精选/账号/FM 等仍由酷狗提供。
  /// 因此这里取「酷狗能力 ∪ 脚本能力」，只剔除蝰蛇母带音质（换源取链无法保证），
  /// 否则搜索/排行榜/FM 等 tab 会被能力过滤隐藏，已固定项点击也会静默失效。
  Set<Cap> get capabilities {
    if (_mode == SourceMode.script) {
      final caps = <Cap>{...kugou.capabilities, ...?_script?.capabilities};
      caps.remove(Cap.vipQuality);
      return caps;
    }
    return current.capabilities;
  }

  /// 脚本是否能直接提供某目录能力。
  ///
  /// 落雪（LX）自定义源只负责取链/歌词/封面，不提供搜索、榜单、歌单等目录能力，
  /// 这类源的目录请求必须由内置音源（酷狗）提供，行为和酷狗模式保持一致。
  bool scriptServes(Cap cap) {
    if (_mode != SourceMode.script) return false;
    final script = _script;
    if (script == null || !script.isReady || script.isLx) return false;
    return script.capabilities.contains(cap);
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
      _showSourceBadge = await _settings.getShowSourceBadge();
      _urlCacheStrategy =
          UrlCacheStrategy.fromName(await _settings.getScriptUrlCacheStrategy());
      _prefetchCount = await _settings.getPrefetchCount();
      _scriptOrder = await _settings.getSourceScriptOrder();
      await _loadFavorites();
      await refreshScripts();
      await _loadActiveScript();
      _bindHealth();
      _initialized = true;
      notifyListeners();
      final script = _script;
      if (_mode == SourceMode.script && script != null) {
        unawaited(_warmUp(script));
      }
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
    final script = _script;
    if (mode == SourceMode.script && script != null) {
      unawaited(_warmUp(script));
    }
  }

  /// 提前启动脚本引擎并探测能力，避免首次播放/封面/歌词时才开始解析，
  /// 也能让 `isLx`、`maxSupportedQuality` 等判断尽早稳定。
  Future<void> _warmUp(ScriptSource script) async {
    try {
      await script.ensureReady();
      notifyListeners();
    } catch (e) {
      debugPrint('[SourceManager] 脚本引擎预启动失败: $e');
    }
  }

  Future<void> setFallbackEnabled(bool value) async {
    _fallbackEnabled = value;
    await _settings.setScriptFallbackToKugou(value);
    notifyListeners();
  }

  /// 播放页是否展示当前歌曲的音源信息（平台 / 脚本处理 / 缓存策略）。
  bool get showSourceBadge => _showSourceBadge;

  Future<void> setShowSourceBadge(bool value) async {
    if (_showSourceBadge == value) return;
    _showSourceBadge = value;
    await _settings.setShowSourceBadge(value);
    notifyListeners();
  }

  Future<void> refreshScripts() async {
    try {
      final loaded = await _scriptRepository.listScripts();
      _scripts = _applyScriptOrder(loaded);
    } catch (e) {
      debugPrint('[SourceManager] 读取脚本列表失败: $e');
      _scripts = const [];
    }
  }

  /// 按用户自定义顺序排列脚本；顺序表里没有的（新导入）排在最前，
  /// 与"刚导入就能在列表顶部看到"的直觉一致。
  List<ScriptManifest> _applyScriptOrder(List<ScriptManifest> loaded) {
    if (_scriptOrder.isEmpty) return loaded;
    final byId = {for (final script in loaded) script.id: script};
    final ordered = <ScriptManifest>[];
    for (final id in _scriptOrder) {
      final script = byId.remove(id);
      if (script != null) ordered.add(script);
    }
    return [...byId.values, ...ordered];
  }

  /// 调整脚本顺序并持久化（音源管理页拖拽排序调用）。
  Future<void> reorderScripts(List<String> orderedIds) async {
    await ensureInitialized();
    final byId = {for (final script in _scripts) script.id: script};
    final ordered = <ScriptManifest>[];
    for (final id in orderedIds) {
      final script = byId.remove(id);
      if (script != null) ordered.add(script);
    }
    ordered.addAll(byId.values);
    _scripts = ordered;
    _scriptOrder = ordered.map((script) => script.id).toList();
    await _settings.setSourceScriptOrder(_scriptOrder);
    notifyListeners();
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
    unawaited(_warmUp(source));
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

  /// 在线导入：抓取 [url] 的脚本/订阅并导入，返回成功导入的列表。
  Future<List<ScriptManifest>> importScriptFromUrl(String url) async {
    await ensureInitialized();
    final imported = await _scriptRepository.importFromUrl(url);
    await refreshScripts();
    // 当前无激活脚本时，启用第一个成功导入的脚本。
    if (_activeScript == null && imported.isNotEmpty) {
      await activateScript(imported.first.id);
    } else {
      notifyListeners();
    }
    return imported;
  }

  /// 读取音源脚本源码（供编辑面板预填）。
  Future<String> getScriptCode(String id) => _scriptRepository.readCode(id);

  /// 编辑音源：用 [code] 替换 [oldId]，编辑当前激活脚本时自动重载引擎。
  Future<ScriptManifest?> editScript({
    required String oldId,
    required String code,
    required String fileName,
  }) async {
    await ensureInitialized();
    final wasActive = _activeScript?.id == oldId;
    final manifest = await _scriptRepository.updateScript(
      oldId,
      code: code,
      fileName: fileName,
    );
    await refreshScripts();
    if (wasActive) {
      // 重新加载脚本引擎，使编辑后的代码立即生效。
      await activateScript(manifest.id);
    } else {
      notifyListeners();
    }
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
    try {
      await source.prepare();
      return await source.selfTest(keyword: keyword);
    } catch (e) {
      return ScriptTestResult(ok: false, message: e.toString());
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
  /// 缓存策略由 [_urlCacheStrategy] 决定（用户在音源设置选择，默认秒开）：
  /// - instant：进程内内存命中即返回，无过期；
  /// - shortTtl：内存命中但超过 [UrlCacheStrategy.ttl] 视为失效；
  /// - disk：把 URL 落盘，重启仍命中。
  ///
  /// 并发同一首歌同一音质时由 [_urlInFlight] 去重，只发一次网络请求。
  /// [isRefresh] 为 true 时强制绕过缓存重新取链（用户点“刷新/重试”）。
  ///
  /// - 酷狗歌曲始终走酷狗实现，换源模式不影响历史/酷狗队列；
  /// - 脚本歌曲先脚本，失败后按开关回落酷狗“同名搜索 + 最佳匹配”。
  ///   `useCache` 仅为兼容旧调用保留，等价于 `!isRefresh`。
  Future<ResolvedUrl?> resolveSongUrl(
    Song song,
    AudioQuality want, {
    bool useCache = true,
    bool isRefresh = false,
  }) async {
    await ensureInitialized();
    _rememberSong(song);
    final refresh = isRefresh || !useCache;
    final key = _urlCacheKey(song, want);

    if (!refresh) {
      final hit = await _cacheLookup(key);
      if (hit != null) return hit;
    }
    final pending = _urlInFlight[key];
    if (pending != null) return pending;

    final future = _resolveUrlUncached(song, want);
    _urlInFlight[key] = future;
    try {
      final resolved = await future;
      if (resolved != null && resolved.url.isNotEmpty) {
        await _cacheStore(key, resolved);
      }
      return resolved;
    } finally {
      _urlInFlight.remove(key);
    }
  }

  static String _urlCacheKey(Song song, AudioQuality want) =>
      '${song.id}_${want.value}';

  /// 「即时秒开」策略下的内存安全 TTL：虽名为无过期，脚本直链 token 仍会失效，
  /// 过期后重新取链，避免长期命中死链。
  static const Duration _instantTtl = Duration(hours: 2);

  /// 命中判断：先查内存，再按策略查磁盘。
  Future<ResolvedUrl?> _cacheLookup(String key) async {
    final mem = _urlCache[key];
    if (mem != null) {
      final ttl = _urlCacheStrategy == UrlCacheStrategy.shortTtl
          ? UrlCacheStrategy.ttl
          : _instantTtl;
      if (DateTime.now().difference(mem.storedAt) <= ttl) {
        // 命中后移到末尾，维持真正的 LRU 顺序（Map 为插入有序，remove+重插即置末）。
        _urlCache.remove(key);
        _urlCache[key] = mem;
        return mem.url;
      }
      _urlCache.remove(key);
    }
    if (_urlCacheStrategy == UrlCacheStrategy.disk) {
      final disk = await _readDiskUrl(key);
      if (disk != null) {
        _urlCache[key] = _CachedUrl(disk, DateTime.now());
        return disk;
      }
    }
    return null;
  }

  Future<void> _cacheStore(String key, ResolvedUrl resolved) async {
    // 先移除再写入，使该 key 落到插入顺序末尾（真 LRU：命中/写入都算最近使用）。
    _urlCache.remove(key);
    _urlCache[key] = _CachedUrl(resolved, DateTime.now());
    if (_urlCache.length > 120) {
      _urlCache.remove(_urlCache.keys.first);
    }
    if (_urlCacheStrategy == UrlCacheStrategy.disk) {
      await _writeDiskUrl(key, resolved);
    }
  }

  static const String _diskUrlPrefix = 'md3_url_cache_';
  static const String _diskUrlIndexKey = 'md3_url_cache_index';
  /// 直链落盘过期时间：token 通常数小时失效，超时即删除避免命中死链。
  static const Duration _diskUrlTtl = Duration(hours: 6);
  /// 落盘条目上限，超出按写入顺序淘汰最旧，防止 SharedPreferences 无限增长。
  static const int _diskUrlMaxEntries = 300;

  Future<void> _writeDiskUrl(String key, ResolvedUrl resolved) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '$_diskUrlPrefix$key',
      jsonEncode({
        'url': resolved.url,
        'code': resolved.actualCode,
        'isTrial': resolved.isTrial,
        'fromFallback': resolved.fromFallback,
        'headers': resolved.headers,
        'storedAt': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    // 维护 FIFO 写入顺序索引，超上限淘汰最旧条目。
    final index = List<String>.from(
        prefs.getStringList(_diskUrlIndexKey) ?? const []);
    index.remove(key);
    index.add(key);
    while (index.length > _diskUrlMaxEntries) {
      final oldest = index.removeAt(0);
      await prefs.remove('$_diskUrlPrefix$oldest');
    }
    await prefs.setStringList(_diskUrlIndexKey, index);
  }

  Future<ResolvedUrl?> _readDiskUrl(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_diskUrlPrefix$key');
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json is! Map) {
        await _evictDiskUrl(prefs, key);
        return null;
      }
      final storedAt = (json['storedAt'] as num?)?.toInt();
      if (storedAt != null &&
          DateTime.now()
                  .difference(
                      DateTime.fromMillisecondsSinceEpoch(storedAt)) >
              _diskUrlTtl) {
        // 过期直链：删除并视为未命中，交给上层重新取链。
        await _evictDiskUrl(prefs, key);
        return null;
      }
      final url = json['url']?.toString() ?? '';
      if (url.isEmpty) {
        await _evictDiskUrl(prefs, key);
        return null;
      }
      final headers = json['headers'] is Map
          ? Map<String, String>.from(json['headers'] as Map)
          : null;
      return ResolvedUrl.fromCode(
        url: url,
        code: json['code']?.toString() ?? '',
        isTrial: json['isTrial'] == true,
        fromFallback: json['fromFallback'] == true,
        headers: headers,
      );
    } catch (_) {
      await _evictDiskUrl(prefs, key);
      return null;
    }
  }

  Future<void> _evictDiskUrl(SharedPreferences prefs, String key) async {
    await prefs.remove('$_diskUrlPrefix$key');
    final index =
        List<String>.from(prefs.getStringList(_diskUrlIndexKey) ?? const []);
    if (index.remove(key)) {
      await prefs.setStringList(_diskUrlIndexKey, index);
    }
  }

  Future<void> _clearDiskUrlCache() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().toList()) {
      if (key.startsWith(_diskUrlPrefix)) {
        await prefs.remove(key);
      }
    }
    await prefs.remove(_diskUrlIndexKey);
    _urlCache.clear();
  }

  /// 最近一次换源脚本取链失败时脚本抛出的原始错误文案，
  /// 供播放器以「正在获取播放链接…」同款副标题形式展示给用户。
  String? lastResolveErrorDetail;
  String? lastResolveErrorSongId;

  void _recordScriptError(Song song, String? message) {
    final text = (message ?? '').trim();
    if (text.isEmpty) return;
    lastResolveErrorSongId = song.id;
    lastResolveErrorDetail = text;
  }

  /// 实际取链（不含缓存层）。
  Future<ResolvedUrl?> _resolveUrlUncached(Song song, AudioQuality want) async {
    // 换源模式：酷狗歌曲优先交给脚本（落雪的 kg 源）取链，
    // 取不到再回落酷狗直链，保证切源失败也能播。
    final script = _script;
    var scriptHandlesKugou = false;
    if (_mode == SourceMode.script &&
        script != null &&
        song.effectivePlatform == 'kugou') {
      // 路由判断依赖脚本探测结果（是否落雪源、有没有 songUrl 能力），
      // 必须先等引擎就绪；失败则直接走酷狗，不影响播放。
      try {
        await script.ensureReady();
      } catch (e) {
        debugPrint('[SourceManager] 脚本引擎启动失败，直接走酷狗: $e');
      }
      scriptHandlesKugou = script.supportsKugouSongs &&
          script.capabilities.contains(Cap.songUrl);
    }
    if (scriptHandlesKugou && script != null) {
      try {
        final resolved = await script.getSongUrl(
          song,
          clampQuality(want, script.maxSupportedQuality),
        );
        if (resolved != null && resolved.url.isNotEmpty) {
          return resolved;
        }
        _recordScriptError(song, script.lastUrlError);
      } catch (e) {
        // 命中限流（429 / tooManyRequests）立即停止，不再回落，避免雪崩。
        if (_isTooManyRequests(e)) {
          debugPrint('[SourceManager] 脚本限流(429)，停止取链: $e');
          _recordScriptError(song, script.lastUrlError ?? e.toString());
          return null;
        }
        debugPrint('[SourceManager] 脚本为酷狗歌曲取链失败，回落酷狗: $e');
        _recordScriptError(song, script.lastUrlError ?? e.toString());
      }
    }

    final source = _sourceFor(song);
    final clamped = clampQuality(want, source.maxSupportedQuality);

    ResolvedUrl? resolved;
    try {
      resolved = await source.getSongUrl(song, clamped);
      if ((resolved == null || resolved.url.isEmpty) &&
          source is ScriptSource) {
        _recordScriptError(song, source.lastUrlError);
      }
    } catch (e) {
      if (_isTooManyRequests(e)) {
        debugPrint('[SourceManager] ${source.id} 限流(429)，停止取链: $e');
        _recordScriptError(
          song,
          source is ScriptSource
              ? (source.lastUrlError ?? e.toString())
              : e.toString(),
        );
        return null;
      }
      debugPrint('[SourceManager] ${source.id} 取链失败: $e');
      _recordScriptError(
        song,
        source is ScriptSource
            ? (source.lastUrlError ?? e.toString())
            : e.toString(),
      );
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
      try {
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
      } catch (e) {
        if (_isTooManyRequests(e)) {
          debugPrint('[SourceManager] 酷狗回落限流(429)，停止: $e');
        } else {
          debugPrint('[SourceManager] 酷狗回落失败: $e');
        }
      }
    }

    if (resolved != null && resolved.url.isNotEmpty) {
      // 回落/直取成功：清掉本曲的失败文案，副标题恢复显示歌手。
      lastResolveErrorDetail = null;
      lastResolveErrorSongId = song.id;
    }
    return resolved;
  }

  /// 上游错误是否为限流（落雪 tooManyRequests / HTTP 429）。
  static bool _isTooManyRequests(Object e) {
    final text = e.toString().toLowerCase();
    return text.contains('429') ||
        text.contains('toomanyrequests') ||
        text.contains('too many requests') ||
        text.contains('请求过于频繁') ||
        text.contains('rate limit');
  }

  Future<List<Song>> search(String keyword, {int page = 1}) async {
    await ensureInitialized();
    final script = _script;
    if (scriptServes(Cap.search)) {
      try {
        final songs = await script!.search(keyword, page: page);
        if (songs.isNotEmpty) {
          for (final song in songs) {
            _rememberSong(song);
          }
          return songs;
        }
      } catch (e) {
        debugPrint('[SourceManager] 脚本搜索失败，回落酷狗: $e');
      }
    }
    // 换源模式的落雪源只有取链能力，目录请求统一由酷狗后端提供。
    final songs = await kugou.search(keyword, page: page);
    for (final song in songs) {
      _rememberSong(song);
    }
    return songs;
  }

  void _rememberSong(Song song) {
    // LRU：已存在先摘掉，重新插到队尾表示“最近使用”。
    _songCache.remove(song.id);
    _songCache[song.id] = song;
    while (_songCache.length > 200) {
      _songCache.remove(_songCache.keys.first);
    }
  }

  /// LRU 读取：命中时把该歌曲移到队尾，避免长期使用的曲目被淘汰。
  Song? _recallSong(String id) {
    final song = _songCache.remove(id);
    if (song != null) _songCache[id] = song;
    return song;
  }

  /// 换源模式下「酷狗歌曲」的文本类资源（封面/歌词）通用路由：
  /// 脚本若就绪且声明支持该平台 + 对应能力，先交给脚本，失败/为空再回落
  /// [_sourceFor] 指向的实现。返回脚本命中值或 `null`（表示未命中需回落）。
  Future<String?> _scriptFirstText(
    Song song,
    Cap cap,
    Future<String?> Function(ScriptSource script) scriptCall,
  ) async {
    final script = _script;
    if (_mode != SourceMode.script ||
        script == null ||
        song.effectivePlatform != 'kugou') {
      return null;
    }
    try {
      await script.ensureReady();
    } catch (e) {
      debugPrint('[SourceManager] 脚本引擎启动失败，${cap.name} 走内置源: $e');
    }
    if (!script.supportsKugouSongs ||
        !script.capabilities.contains(cap)) {
      return null;
    }
    try {
      final value = await scriptCall(script);
      if (value != null && value.isNotEmpty) return value;
    } catch (e) {
      debugPrint('[SourceManager] 脚本 ${cap.name} 失败，回落内置源: $e');
    }
    return null;
  }

  Future<String?> getCover(Song song) async {
    await ensureInitialized();
    // 换源模式下所有平台（含酷狗官方）封面统一落盘缓存：离线可用，
    // 同时规避部分平台封面防盗链导致播放页偶发加载失败。
    final shouldCache = _mode == SourceMode.script && song.isOnline;
    if (shouldCache) {
      final cached = ScriptMediaCacheService.instance.cachedCoverUrl(song.id);
      if (cached != null) return cached;
    }
    final viaScript =
        await _scriptFirstText(song, Cap.cover, (script) => script.getCover(song));
    final url = viaScript ?? await _sourceFor(song).getCover(song);
    if (!shouldCache || url == null || url.isEmpty) return url;
    return await ScriptMediaCacheService.instance.cacheCover(song.id, url) ??
        url;
  }

  Future<String?> getLyric(Song song) async {
    await ensureInitialized();
    final viaScript = await _scriptFirstText(
        song, Cap.lyric, (script) => script.getLyric(song));
    return viaScript ?? _sourceFor(song).getLyric(song);
  }

  /// KugouProvider 歌词入口的脚本桥：只处理 `script::` 前缀的 id。
  Future<String?> getScriptLyric(String songId, {String? songName}) async {
    final identity = SongIdentity.tryParse(songId);
    if (identity == null) return null;
    final script = _script;
    if (script == null) return null;
    if (script.id != identity.platform) {
      // 换源模式下目录由内置平台（kw/tx/wy/mg）提供，歌曲 id 的平台就是
      // 'kuwo'/'qq' 等，与脚本 id 不同；这类歌曲仍交给同一个 LX 脚本取词。
      try {
        await script.ensureReady();
      } catch (_) {
        return null;
      }
      const lxPlatforms = {'kuwo', 'kugou', 'qq', 'netease', 'migu'};
      if (!script.isLx || !lxPlatforms.contains(identity.platform)) return null;
    }
    final song = _recallSong(songId) ??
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
    final script = _script;
    if (scriptServes(Cap.rankList)) {
      try {
        final ranks = await script!.getRankList();
        if (ranks != null && ranks.isNotEmpty) return ranks;
      } catch (e) {
        debugPrint('[SourceManager] 脚本榜单失败，回落酷狗: $e');
      }
    }
    return kugou.getRankList();
  }

  Future<List<PlaylistCard>?> getFeaturedPlaylists({int page = 1}) async {
    await ensureInitialized();
    final script = _script;
    if (scriptServes(Cap.featured)) {
      try {
        final cards = await script!.getFeaturedPlaylists(page: page);
        if (cards != null && cards.isNotEmpty) return cards;
      } catch (e) {
        debugPrint('[SourceManager] 脚本精选失败，回落酷狗: $e');
      }
    }
    return kugou.getFeaturedPlaylists(page: page);
  }

  Future<List<PlaylistCard>?> getDailyRecommend() async {
    await ensureInitialized();
    final script = _script;
    if (scriptServes(Cap.dailyPublic)) {
      try {
        final cards = await script!.getDailyRecommend();
        if (cards != null && cards.isNotEmpty) {
          for (final card in cards) {
            for (final song in card.songs) {
              _rememberSong(song);
            }
          }
          return cards;
        }
      } catch (e) {
        debugPrint('[SourceManager] 脚本每日推荐失败，回落酷狗: $e');
      }
    }
    final cards = await kugou.getDailyRecommend();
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
    final script = _script;
    if (scriptServes(Cap.playlistDetail)) {
      try {
        final songs = await script!.getPlaylist(ref);
        if (songs != null && songs.isNotEmpty) {
          for (final song in songs) {
            _rememberSong(song);
          }
          return songs;
        }
      } catch (e) {
        debugPrint('[SourceManager] 脚本歌单失败，回落酷狗: $e');
      }
    }
    final songs = await kugou.getPlaylist(ref);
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
    final encoded = list.map((item) => jsonEncode(item.toJson())).toList();
    notifyListeners();
    // 落盘走串行链，调用方仍 await 到本次写入完成。
    final write = _favoritesChain.then(
      (_) async => prefs.setStringList('$_favoritePrefix$platform', encoded),
    );
    _favoritesChain = write.then<void>((_) {}, onError: (_) {});
    await write;
  }

  // ==================== 健康流 ====================

  void _bindHealth() {
    _healthSub?.cancel();
    _healthSub = current.health.listen((health) {
      _lastHealth = health;
      _healthHistory.add(health);
      if (_healthHistory.length > _healthHistoryCap) {
        _healthHistory.removeAt(0);
      }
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
