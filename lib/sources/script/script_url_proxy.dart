import 'dart:io';
import 'dart:math';

import '../../core/source/music_source.dart';
import '../../core/source/quality_map.dart';
import '../../core/source/source_manager.dart';
import '../../data/models/song.dart';

/// 脚本直链的本地中转。
///
/// DLNA 设备拉流时 URL 必须长期稳定；脚本直链常有 token/时效。
/// 这里暴露 `127.0.0.1` 稳定 URL，真正拉流时再向脚本要一次新地址。
///
/// 本机播放时调用方已解析出直链（[register] 的 `resolved`），首个请求直接
/// 复用该直链，避免"解析一次 → 播放器请求代理又解析一次"造成的双重延迟；
/// 直链失效（401/403/404/410）时自动刷新一次。
class ScriptUrlProxy {
  ScriptUrlProxy._();

  static final ScriptUrlProxy instance = ScriptUrlProxy._();

  HttpServer? _server;
  String? _lanIp;
  final Map<String, _ProxyEntry> _entries = {};
  final Random _random = Random.secure();

  Future<String?> register(Song song, AudioQuality quality,
      {bool loopback = false, ResolvedUrl? resolved}) async {
    try {
      await _ensureStarted();
      final server = _server;
      if (server == null) return null;
      final token =
          '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
          '${_random.nextInt(1 << 30).toRadixString(36)}';
      _entries[token] = _ProxyEntry(
        song: song,
        quality: quality,
        // 播放器可能在曲末/切歌后仍复用该地址，有效期放宽到 6 小时；
        // 直链过期由 [_handle] 的失败重试兜底刷新。
        expiresAt: DateTime.now().add(const Duration(hours: 6)),
        resolved: resolved,
      );
      _cleanup();
      // 本机播放走 127.0.0.1 回环（明文一定被放行）；DLNA 设备在局域网
      // 另一台机器上，不能给 127.0.0.1，需要局域网 IP。
      if (loopback) return 'http://127.0.0.1:${server.port}/md3/$token';
      final ip = _lanIp ??= await _findLanIp();
      if (ip == null) return null;
      return 'http://$ip:${server.port}/md3/$token';
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureStarted() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server = server;
    server.listen(_handle, onError: (_) {});
  }

  Future<String?> _findLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        final name = interface.name.toLowerCase();
        if (!name.startsWith('wlan') &&
            !name.startsWith('ap') &&
            !name.startsWith('eth')) {
          continue;
        }
        for (final address in interface.addresses) {
          if (!address.isLoopback) return address.address;
        }
      }
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (!address.isLoopback) return address.address;
        }
      }
    } catch (_) {}
    return null;
  }

  void _cleanup() {
    final now = DateTime.now();
    _entries.removeWhere((_, entry) => entry.expiresAt.isBefore(now));
  }

  Future<void> _handle(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    final token = segments.isEmpty ? '' : segments.last;
    final entry = _entries[token];
    if (entry == null || entry.expiresAt.isBefore(DateTime.now())) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    // 最多两次：先复用已解析直链；直链失效时刷新一次再重试。
    for (var attempt = 0; attempt < 2; attempt++) {
      final resolved = await entry.resolve(refresh: attempt > 0);
      if (resolved == null || resolved.url.isEmpty) {
        continue;
      }
      final retry = await _forward(request, resolved, allowRetry: attempt == 0);
      if (!retry) return;
      entry.invalidate();
    }

    try {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
    } catch (_) {}
  }

  /// 转发一次上游请求；返回 true 表示"未写响应、可换新直链重试"。
  Future<bool> _forward(
    HttpRequest request,
    ResolvedUrl resolved, {
    required bool allowRetry,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    var started = false;
    try {
      final upstream = await client.openUrl(
        request.method,
        Uri.parse(resolved.url),
      );
      resolved.headers?.forEach((name, value) {
        try {
          upstream.headers.set(name, value);
        } catch (_) {}
      });
      for (final name in const [
        'range',
        'user-agent',
        'accept',
        'referer',
      ]) {
        final value = request.headers.value(name);
        if (value != null && value.isNotEmpty) {
          try {
            upstream.headers.set(name, value);
          } catch (_) {}
        }
      }
      final response = await upstream.close();
      // 直链 token 过期时 CDN 常回 403/404：换一条新直链重试。
      if (allowRetry && _isExpiredStatus(response.statusCode)) {
        return true;
      }
      request.response.statusCode = response.statusCode;
      started = true;
      for (final name in const [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
        'last-modified',
        'etag',
      ]) {
        final value = response.headers.value(name);
        if (value != null && value.isNotEmpty) {
          try {
            request.response.headers.set(name, value);
          } catch (_) {}
        }
      }
      if (request.method == 'HEAD') {
        await request.response.close();
      } else {
        await response.pipe(request.response);
      }
      return false;
    } catch (_) {
      // 尚未写出响应头：允许换新直链重试；否则只能就地收口为 502。
      if (!started && allowRetry) return true;
      try {
        if (!started) request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
      return false;
    } finally {
      client.close(force: true);
    }
  }

  static bool _isExpiredStatus(int statusCode) =>
      statusCode == HttpStatus.unauthorized ||
      statusCode == HttpStatus.forbidden ||
      statusCode == HttpStatus.notFound ||
      statusCode == HttpStatus.gone;
}

class _ProxyEntry {
  _ProxyEntry({
    required this.song,
    required this.quality,
    required this.expiresAt,
    ResolvedUrl? resolved,
  })  : _resolved = resolved,
        _resolvedAt = resolved == null ? null : DateTime.now();

  /// 同一首曲目的直链复用窗口：窗口内播放/拖动进度都不再向脚本要链接。
  static const Duration _reuseWindow = Duration(minutes: 10);

  final Song song;
  final AudioQuality quality;
  final DateTime expiresAt;

  ResolvedUrl? _resolved;
  DateTime? _resolvedAt;
  Future<ResolvedUrl?>? _resolving;

  bool get _hasReusable {
    final at = _resolvedAt;
    return _resolved != null &&
        at != null &&
        DateTime.now().difference(at) < _reuseWindow;
  }

  /// 取可播放直链：命中复用窗口直接返回，否则解析（并发请求共享同一次解析）。
  Future<ResolvedUrl?> resolve({bool refresh = false}) {
    if (!refresh && _hasReusable) return Future.value(_resolved);
    final pending = _resolving;
    if (pending != null) return pending;
    final future = SourceManager.instance
        .resolveSongUrl(song, quality, isRefresh: refresh)
        .then((value) {
      if (value != null && value.url.isNotEmpty) {
        _resolved = value;
        _resolvedAt = DateTime.now();
        return value;
      }
      return null;
    }).whenComplete(() => _resolving = null);
    _resolving = future;
    return future;
  }

  void invalidate() {
    _resolved = null;
    _resolvedAt = null;
  }
}
