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
class ScriptUrlProxy {
  ScriptUrlProxy._();

  static final ScriptUrlProxy instance = ScriptUrlProxy._();

  HttpServer? _server;
  String? _lanIp;
  final Map<String, _ProxyEntry> _entries = {};
  final Random _random = Random.secure();

  Future<String?> register(Song song, AudioQuality quality) async {
    try {
      await _ensureStarted();
      final server = _server;
      if (server == null) return null;
      final ip = _lanIp ??= await _findLanIp();
      if (ip == null) return null;
      final token =
          '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
          '${_random.nextInt(1 << 30).toRadixString(36)}';
      _entries[token] = _ProxyEntry(
        song: song,
        quality: quality,
        expiresAt: DateTime.now().add(const Duration(minutes: 30)),
      );
      _cleanup();
      // DLNA 设备在局域网另一台机器上，不能给 127.0.0.1。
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

    final resolved = await SourceManager.instance.resolveSongUrl(
      entry.song,
      entry.quality,
      useCache: false,
    );
    if (resolved == null || resolved.url.isEmpty) {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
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
      request.response.statusCode = response.statusCode;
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
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    } finally {
      client.close(force: true);
    }
  }
}

class _ProxyEntry {
  final Song song;
  final AudioQuality quality;
  final DateTime expiresAt;

  const _ProxyEntry({
    required this.song,
    required this.quality,
    required this.expiresAt,
  });
}
