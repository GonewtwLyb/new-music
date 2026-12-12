import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 换源模式下脚本歌曲的「封面 / 歌词」磁盘缓存。
///
/// 与 [AudioFileCacheService]（整曲音频）互补：
/// - 封面：下载图片字节落盘，播放页优先读本地文件。部分平台封面带防盗链，
///   直接交给 `Image.network` 会偶发加载失败（表现为封面时有时无），
///   落盘后由本地文件稳定显示，同时离线也能看到封面；
/// - 歌词：脚本返回的 LRC 文本落盘，重复播放/离线时直接读缓存。
///
/// 仅缓存脚本取回的内容，内置酷狗源仍走原有在线/本地歌词链路。
class ScriptMediaCacheService extends ChangeNotifier {
  ScriptMediaCacheService._();

  static final ScriptMediaCacheService instance = ScriptMediaCacheService._();

  static const String _rootDirName = 'md3_media_cache';
  static const String _coverDirName = 'covers';
  static const String _lyricDirName = 'lyrics';

  /// 封面缓存默认上限 600MB。
  static const int kDefaultCoverMaxBytes = 600 * 1024 * 1024;

  /// 歌词缓存默认上限 300MB。
  static const int kDefaultLyricMaxBytes = 300 * 1024 * 1024;

  /// 单张封面下载超时；超时则回退使用原 URL，不阻塞播放。
  static const Duration _downloadTimeout = Duration(seconds: 6);

  Directory? _coverDir;
  Directory? _lyricDir;
  Future<void>? _initFuture;

  /// 同一首歌并发取封面时共享一次下载。
  final Map<String, Future<String?>> _coverInFlight = {};

  /// 正在按容量淘汰的目录集合（按目录键控，避免封面/歌词互斥导致对方淘汰被跳过）。
  final Set<String> _evictingDirs = <String>{};

  Future<void> ensureInit() => _initFuture ??= _init();

  Future<void> _init() async {
    try {
      final base = await getApplicationDocumentsDirectory();
      final root = Directory(
        '${base.path}${Platform.pathSeparator}$_rootDirName',
      );
      final covers = Directory(
        '${root.path}${Platform.pathSeparator}$_coverDirName',
      );
      final lyrics = Directory(
        '${root.path}${Platform.pathSeparator}$_lyricDirName',
      );
      if (!await covers.exists()) await covers.create(recursive: true);
      if (!await lyrics.exists()) await lyrics.create(recursive: true);
      _coverDir = covers;
      _lyricDir = lyrics;
      unawaited(_enforceCap(covers, kDefaultCoverMaxBytes));
      unawaited(_enforceCap(lyrics, kDefaultLyricMaxBytes));
    } catch (e) {
      debugPrint('[ScriptMediaCache] 初始化缓存目录失败: $e');
    }
  }

  static String _hashKey(String identity) =>
      sha256.convert(utf8.encode(identity)).toString();

  File? _coverFileFor(String identity) {
    final dir = _coverDir;
    if (dir == null) return null;
    final name = '${_hashKey(identity)}.img';
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  File? _lyricFileFor(String identity) {
    final dir = _lyricDir;
    if (dir == null) return null;
    final name = '${_hashKey(identity)}.lrc';
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  /// 已落盘的封面本地地址（`file://`），未缓存返回 null。
  String? cachedCoverUrl(String identity) {
    final file = _coverFileFor(identity);
    if (file == null) return null;
    try {
      if (file.existsSync() && file.lengthSync() > 0) {
        return file.uri.toString();
      }
    } catch (_) {}
    return null;
  }

  /// 下载并缓存封面，返回本地 `file://` 地址；失败返回 null。
  ///
  /// 仅接受 http/https 地址；`data:` 等内联图片原样返回，由调用方决定。
  Future<String?> cacheCover(String identity, String url) {
    final cached = cachedCoverUrl(identity);
    if (cached != null) return Future.value(cached);
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return Future.value(null);
    }
    final pending = _coverInFlight[identity];
    if (pending != null) return pending;
    final future = _downloadCover(identity, url).whenComplete(() {
      _coverInFlight.remove(identity);
    });
    _coverInFlight[identity] = future;
    return future;
  }

  Future<String?> _downloadCover(String identity, String url) async {
    await ensureInit();
    final file = _coverFileFor(identity);
    if (file == null) return null;
    final client = HttpClient()..connectionTimeout = _downloadTimeout;
    File? temp;
    try {
      final uri = Uri.parse(url);
      final request = await client.getUrl(uri).timeout(_downloadTimeout);
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36',
      );
      // 部分平台封面 CDN 带防盗链，补同源 Referer 提升成功率。
      request.headers.set(
        HttpHeaders.refererHeader,
        '${uri.scheme}://${uri.host}/',
      );
      final response = await request.close().timeout(_downloadTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        return null;
      }
      temp = File('${file.path}.tmp');
      final sink = temp.openWrite();
      var length = 0;
      try {
        await for (final chunk in response) {
          length += chunk.length;
          // 防御性上限：封面不应该超过 12MB。
          if (length > 12 * 1024 * 1024) break;
          sink.add(chunk);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (length == 0) {
        if (await temp.exists()) await temp.delete();
        return null;
      }
      if (await file.exists()) await file.delete();
      await temp.rename(file.path);
      temp = null;
      unawaited(_enforceCap(_coverDir!, kDefaultCoverMaxBytes));
      return file.uri.toString();
    } catch (e) {
      debugPrint('[ScriptMediaCache] 封面下载失败: $e');
      return null;
    } finally {
      client.close(force: true);
      if (temp != null) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
      }
    }
  }

  /// 读取已缓存的歌词文本；未缓存返回 null。
  Future<String?> cachedLyric(String identity) async {
    await ensureInit();
    final file = _lyricFileFor(identity);
    if (file == null) return null;
    try {
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      return text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// 缓存歌词文本（LRC）。空文本忽略。
  Future<void> cacheLyric(String identity, String text) async {
    if (text.trim().isEmpty) return;
    await ensureInit();
    final file = _lyricFileFor(identity);
    if (file == null) return;
    File? temp;
    try {
      temp = File('${file.path}.tmp');
      await temp.writeAsString(text, flush: true);
      if (await file.exists()) await file.delete();
      await temp.rename(file.path);
      temp = null;
      unawaited(_enforceCap(_lyricDir!, kDefaultLyricMaxBytes));
      notifyListeners();
    } catch (e) {
      debugPrint('[ScriptMediaCache] 歌词缓存失败: $e');
    } finally {
      if (temp != null) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
      }
    }
  }

  Future<int> coverSizeBytes() async => _dirSize(_coverDir);

  Future<int> lyricSizeBytes() async => _dirSize(_lyricDir);

  Future<int> _dirSize(Directory? dir) async {
    if (dir == null || !await dir.exists()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  /// 清空封面缓存，返回清理的字节数。
  Future<int> clearCovers() async {
    final bytes = await coverSizeBytes();
    await _clearDir(_coverDir);
    notifyListeners();
    return bytes;
  }

  /// 清空歌词缓存，返回清理的字节数。
  Future<int> clearLyrics() async {
    final bytes = await lyricSizeBytes();
    await _clearDir(_lyricDir);
    notifyListeners();
    return bytes;
  }

  Future<void> _clearDir(Directory? dir) async {
    if (dir == null || !await dir.exists()) return;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[ScriptMediaCache] 清理缓存失败: $e');
    }
  }

  /// 按最后修改时间 LRU 淘汰，直到不超过上限。
  Future<void> _enforceCap(Directory dir, int maxBytes) async {
    if (!_evictingDirs.add(dir.path)) return;
    try {
      final files = <({File file, DateTime modified, int length})>[];
      var total = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File || entity.path.endsWith('.tmp')) continue;
        try {
          final length = await entity.length();
          final modified = await entity.lastModified();
          files.add((file: entity, modified: modified, length: length));
          total += length;
        } catch (_) {}
      }
      if (total <= maxBytes) return;
      files.sort((a, b) => a.modified.compareTo(b.modified));
      for (final item in files) {
        if (total <= maxBytes) break;
        try {
          await item.file.delete();
          total -= item.length;
        } catch (_) {}
      }
    } finally {
      _evictingDirs.remove(dir.path);
    }
  }
}
