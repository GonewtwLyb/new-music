import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/song.dart';
import 'quality_map.dart';

/// 换源模式脚本源歌曲的「音频字节缓存」服务（仅 io 平台，离线也能听）。
///
/// 设计对齐落雪（LX Music）的「歌曲缓存 + 资源缓存管理」：
/// - 持久目录缓存整曲音频字节，文件名稳定可寻；
/// - 本地优先：完整缓存命中直接播放本地文件，不再脚本取链；
/// - 边播边缓存：未完整缓存时由 `LockCachingAudioSource` 边播边落盘，
///   下满一次后下次自动转「本地优先」；
/// - 容量上限（默认 2GB）+ 按最后修改时间 LRU 淘汰；
/// - 仅「换源脚本模式 + disk 策略 + 脚本源在线歌曲」生效，
///   内置酷狗源 / WebDAV / 本地曲不做字节缓存。
class AudioFileCacheService extends ChangeNotifier {
  AudioFileCacheService._();

  static final AudioFileCacheService instance = AudioFileCacheService._();

  /// 持久缓存子目录名（放在应用文档目录下，重启不丢；勿用临时目录）。
  static const String _dirName = 'md3_audio_cache';

  /// 容量上限持久化键。
  static const String _maxBytesKey = 'settings_source_audio_cache_max_bytes';

  /// 实际音质标签的持久化文件名（与音频文件同目录，索引 / 容量统计需忽略它）。
  static const String _qualityIndexName = '_quality_index.json';

  /// 默认上限 2GB。
  static const int kDefaultMaxBytes = 2 * 1024 * 1024 * 1024;

  /// 可选上限档位（设置页下拉）。
  static const List<int> maxBytesOptions = [
    512 * 1024 * 1024,
    1024 * 1024 * 1024,
    2 * 1024 * 1024 * 1024,
    5 * 1024 * 1024 * 1024,
  ];

  /// 已知的音频扩展名白名单（用于从直链推断落盘文件名后缀）。
  static const Set<String> _audioExts = {
    'mp3', 'flac', 'm4a', 'aac', 'wav', 'ogg', 'ape', 'wma',
  };

  Directory? _dir;
  bool _initializing = false;
  int _maxBytes = kDefaultMaxBytes;
  bool _maxLoaded = false;

  /// 已完整缓存的「文件前缀」集合（`<idHash>_<quality>`），O(1) 判定。
  final Set<String> _cachedPrefixes = <String>{};

  /// 已完整缓存的「歌曲 id 哈希」集合（任一音质），供列表 / 播放页角标快速判定。
  final Set<String> _cachedIdHashes = <String>{};

  /// 已完整缓存的「文件前缀 → 正式文件路径」索引（O(1) 命中，避免每次全目录同步扫描）。
  final Map<String, String> _cachedPaths = <String, String>{};

  /// 索引建立时对应的目录 mtime；目录未发生增删即可信任索引做 O(1) 判空。
  DateTime? _indexStamp;

  /// 测试 / 调试注入目录时置 true：禁用「信任索引快速判空」，始终扫描以匹配直接写文件。
  bool _forceScan = false;

  /// 「缓存前缀 → 实际播放音质码」：请求音质与实际音质不一致时用于标签展示（源端降档）。
  final Map<String, String> _qualityByPrefix = <String, String>{};
  bool _qualityLoaded = false;

  int get maxBytes => _maxBytes;

  /// 测试专用：注入缓存目录，跳过 path_provider（ensureInit 见 _dir 非空即早返回）。
  @visibleForTesting
  void debugSetDir(Directory dir) {
    _dir = dir;
    _maxLoaded = true;
    // 测试里直接向目录写文件，绕过 LockCachingAudioSource，故始终扫描以匹配真实落盘。
    _forceScan = true;
  }

  /// 解析持久缓存目录（幂等）。首次会顺带做一次容量收敛。
  Future<void> ensureInit() async {
    await _loadMax();
    if (_dir != null) return;
    if (_initializing) return;
    _initializing = true;
    try {
      final base = await getApplicationDocumentsDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}$_dirName');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      _dir = dir;
    } catch (e) {
      debugPrint('[AudioFileCache] 初始化缓存目录失败: $e');
    } finally {
      _initializing = false;
    }
    // 启动时先建立「已缓存」索引（让角标冷启动即可用），并顺带收敛容量。
    await _loadQualityIndex();
    await refreshIndex();
    unawaited(enforceMaxBytes());
  }

  Future<void> _loadMax() async {
    if (_maxLoaded) return;
    _maxLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _maxBytes = prefs.getInt(_maxBytesKey) ?? kDefaultMaxBytes;
    } catch (_) {}
  }

  Future<void> setMaxBytes(int bytes) async {
    _maxBytes = bytes;
    _maxLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_maxBytesKey, bytes);
    } catch (_) {}
    notifyListeners();
    await enforceMaxBytes();
  }

  /// 歌曲 id 的稳定哈希前 32 位（与文件名前缀同源）。
  @visibleForTesting
  String idHashFor(String songId) =>
      sha256.convert(utf8.encode(songId)).toString().substring(0, 32);

  /// 稳定文件名前缀：`sha256(songId)` 截断 + 音质码。读写两侧一致，不依赖 url。
  @visibleForTesting
  String prefixFor(Song song, AudioQuality want) =>
      '${idHashFor(song.id)}_${want.value}';

  /// 从播放直链推断落盘扩展名；拿不到时按音质兜底（无损→flac，其余→mp3）。
  @visibleForTesting
  String deriveExt(String? url, AudioQuality want) {
    if (url != null && url.isNotEmpty) {
      try {
        final path = Uri.parse(url).path;
        final dot = path.lastIndexOf('.');
        if (dot > 0 && dot < path.length - 1) {
          final ext = path.substring(dot + 1).toLowerCase();
          if (_audioExts.contains(ext)) return ext;
        }
      } catch (_) {}
    }
    return (want == AudioQuality.flac || want == AudioQuality.hires)
        ? 'flac'
        : 'mp3';
  }

  /// 边播边缓存写入目标文件（未完整缓存时使用）。目录未就绪返回 null。
  File? cacheFileFor(Song song, AudioQuality want, String? url) {
    final dir = _dir;
    if (dir == null) return null;
    final ext = deriveExt(url, want);
    return File(
      '${dir.path}${Platform.pathSeparator}${prefixFor(song, want)}.$ext',
    );
  }

  /// 本地完整缓存优先：命中返回 `file://` 播放地址，否则 null。
  ///
  /// 「完整缓存」判定＝存在同前缀、非 `.part`/`.mime` 旁路文件且非空
  /// （`LockCachingAudioSource` 仅在整曲下载完成后才把 `.part` rename 为正式文件）。
  String? fullyCachedFileUrl(Song song, AudioQuality want) {
    final dir = _dir;
    if (dir == null) return null;
    final prefix = prefixFor(song, want);
    // 快路径 1：索引里已记录该前缀 → 直接校验正式文件（O(1)，无需扫描）。
    final indexed = _cachedPaths[prefix];
    if (indexed != null) {
      try {
        if (File(indexed).lengthSync() > 0) {
          return Uri.file(indexed).toString();
        }
      } catch (_) {}
      _cachedPaths.remove(prefix);
    }
    if (!dir.existsSync()) return null;
    // 快路径 2：索引仍有效（目录 mtime 未变、非测试强制扫描）且不含此前缀 → 明确未缓存。
    final stamp = _dirStamp(dir);
    if (!_forceScan &&
        _indexStamp != null &&
        stamp != null &&
        stamp == _indexStamp) {
      return null;
    }
    // 慢路径：索引过期 / 缺失（有新落盘文件）时扫描一次，并重建全量前缀路径索引。
    try {
      final paths = <String, String>{};
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = _baseName(entity.path);
        if (name == _qualityIndexName) continue;
        if (name.endsWith('.part') || name.endsWith('.mime')) continue;
        if (name.endsWith('.tmp')) continue;
        if (_safeLength(entity) <= 0) continue;
        final dot = name.lastIndexOf('.');
        final p = dot > 0 ? name.substring(0, dot) : name;
        paths[p] = entity.path;
      }
      _cachedPaths
        ..clear()
        ..addAll(paths);
      _indexStamp = _dirStamp(dir);
      final hit = paths[prefix];
      return hit == null ? null : Uri.file(hit).toString();
    } catch (e) {
      debugPrint('[AudioFileCache] 扫描缓存失败: $e');
    }
    return null;
  }

  /// 重建「已缓存」索引（只统计完整正式文件，忽略 `.part`/`.mime`）。
  /// 索引变化时通知监听者，供列表角标 / 播放页标识实时刷新。
  Future<void> refreshIndex() async {
    final dir = _dir;
    final prefixes = <String>{};
    final ids = <String>{};
    final paths = <String, String>{};
    if (dir != null && dir.existsSync()) {
      for (final f in _finalFiles(dir)) {
        if (_safeLength(f) <= 0) continue;
        final name = _baseName(f.path);
        final dot = name.lastIndexOf('.');
        final prefix = dot > 0 ? name.substring(0, dot) : name;
        prefixes.add(prefix);
        paths[prefix] = f.path;
        final sep = prefix.indexOf('_');
        if (sep > 0) ids.add(prefix.substring(0, sep));
      }
      _indexStamp = _dirStamp(dir);
    }
    final changed = !setEquals(prefixes, _cachedPrefixes);
    _cachedPrefixes
      ..clear()
      ..addAll(prefixes);
    _cachedIdHashes
      ..clear()
      ..addAll(ids);
    _cachedPaths
      ..clear()
      ..addAll(paths);
    if (changed) notifyListeners();
  }

  /// 该歌曲「任一音质」是否已完整缓存（O(1)，供列表 / 标识快速判断）。
  bool isCached(Song song) => _cachedIdHashes.contains(idHashFor(song.id));

  /// 该歌曲「指定音质」是否已完整缓存（O(1)）。
  bool isCachedAt(Song song, AudioQuality want) =>
      _cachedPrefixes.contains(prefixFor(song, want));

  /// 缓存命中时查询落盘时记录的实际播放音质码；未知返回 null。
  String? actualQualityFor(Song song, AudioQuality want) {
    if (_dir == null) return null;
    return _qualityByPrefix[prefixFor(song, want)];
  }

  /// 记录某请求音质对应的「实际播放音质码」（源端可能降档），供缓存命中时展示真实档位。
  void recordCacheQuality(Song song, AudioQuality want, String actualCode) {
    if (_dir == null || actualCode.isEmpty) return;
    final prefix = prefixFor(song, want);
    if (_qualityByPrefix[prefix] == actualCode) return;
    _qualityByPrefix[prefix] = actualCode;
    unawaited(_saveQualityIndex());
  }

  Future<void> _loadQualityIndex() async {
    if (_qualityLoaded) return;
    final dir = _dir;
    if (dir == null) return;
    _qualityLoaded = true;
    try {
      final f = File('${dir.path}${Platform.pathSeparator}$_qualityIndexName');
      if (!await f.exists()) return;
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((k, v) {
          if (k is String && v is String) _qualityByPrefix[k] = v;
        });
      }
    } catch (e) {
      debugPrint('[AudioFileCache] 读取音质索引失败: $e');
    }
  }

  Future<void> _saveQualityIndex() async {
    final dir = _dir;
    if (dir == null) return;
    try {
      final f = File('${dir.path}${Platform.pathSeparator}$_qualityIndexName');
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(_qualityByPrefix), flush: true);
      if (await f.exists()) await f.delete();
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('[AudioFileCache] 保存音质索引失败: $e');
    }
  }

  static DateTime? _dirStamp(Directory dir) {
    try {
      return dir.statSync().modified;
    } catch (_) {
      return null;
    }
  }

  /// 当前缓存占用字节数（仅正式文件，不含 `.part`/`.mime`）。
  Future<int> cacheSizeBytes() async {
    await ensureInit();
    final dir = _dir;
    if (dir == null || !dir.existsSync()) return 0;
    int total = 0;
    for (final f in _finalFiles(dir)) {
      total += _safeLength(f);
    }
    return total;
  }

  /// 清空全部音频缓存（含 `.part`/`.mime` 旁路文件）。
  Future<void> clearAll() async {
    await ensureInit();
    final dir = _dir;
    if (dir == null) return;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
    _qualityByPrefix.clear();
    await refreshIndex();
  }

  /// 容量收敛：超过上限按最后修改时间（LRU）删除最旧，直到达标。
  Future<void> enforceMaxBytes() async {
    await _loadMax();
    final dir = _dir;
    if (dir == null || !dir.existsSync()) {
      await refreshIndex();
      return;
    }
    // 先把最新落盘文件同步进「已缓存」索引（含本次刚下完的新歌），再做容量收敛；
    // 即便未超限也能让列表 / 播放页角标及时刷新。
    await refreshIndex();
    final files = _finalFiles(dir);
    if (files.isEmpty) return;
    int total = 0;
    final sizes = <String, int>{};
    final times = <String, DateTime>{};
    for (final f in files) {
      final len = _safeLength(f);
      sizes[f.path] = len;
      times[f.path] = _safeModified(f);
      total += len;
    }
    if (total <= _maxBytes) return;
    files.sort((a, b) => times[a.path]!.compareTo(times[b.path]!));
    for (final f in files) {
      if (total <= _maxBytes) break;
      try {
        await f.delete();
        total -= sizes[f.path] ?? 0;
      } catch (_) {}
    }
    await refreshIndex();
    // 淘汰可能删掉了部分前缀：清理并持久化音质标签，避免留下指向已删除缓存的记录。
    if (_qualityByPrefix.isNotEmpty &&
        _qualityByPrefix.keys.any((k) => !_cachedPrefixes.contains(k))) {
      _qualityByPrefix.removeWhere((k, _) => !_cachedPrefixes.contains(k));
      unawaited(_saveQualityIndex());
    }
  }

  List<File> _finalFiles(Directory dir) {
    final out = <File>[];
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = _baseName(entity.path);
        if (name == _qualityIndexName) continue;
        if (name.endsWith('.part') || name.endsWith('.mime')) continue;
        if (name.endsWith('.tmp')) continue;
        out.add(entity);
      }
    } catch (_) {}
    return out;
  }

  static String _baseName(String path) {
    final i = path.lastIndexOf(Platform.pathSeparator);
    return i >= 0 ? path.substring(i + 1) : path;
  }

  static int _safeLength(File f) {
    try {
      return f.lengthSync();
    } catch (_) {
      return 0;
    }
  }

  static DateTime _safeModified(File f) {
    try {
      return f.lastModifiedSync();
    } catch (_) {
      return DateTime.fromMillisecondsSinceEpoch(0);
    }
  }
}
