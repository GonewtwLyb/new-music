import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Dart 侧 user-api 桥。
///
/// 只处理“必须落到宿主”的能力：HTTP、消息提示、兜底 hash。
/// 同步 crypto 已在 preload 的 JS 内实现，避免阻塞 JS 同步调用。
class UserApiBridge {
  UserApiBridge({this.onShowMessage});

  final void Function(String message)? onShowMessage;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20);

  Future<Map<String, dynamic>> handle(
    String type,
    Map<String, dynamic> payload,
  ) async {
    switch (type) {
      case 'http':
        return _http(payload);
      case 'showMessage':
        final message = payload['message']?.toString() ?? '';
        onShowMessage?.call(message);
        return {'ok': true};
      case 'md5':
        final text = payload['text']?.toString() ?? '';
        return {'value': md5.convert(utf8.encode(text)).toString()};
      case 'base64Encode':
        final text = payload['text']?.toString() ?? '';
        return {'value': base64Encode(utf8.encode(text))};
      case 'base64Decode':
        final text = payload['text']?.toString() ?? '';
        return {'value': utf8.decode(base64Decode(text), allowMalformed: true)};
      case 'zlibInflate':
        final data = base64Decode(payload['data']?.toString() ?? '');
        return {'value': base64Encode(ZLibCodec().decode(data))};
      case 'zlibDeflate':
        final data = base64Decode(payload['data']?.toString() ?? '');
        return {'value': base64Encode(ZLibCodec().encode(data))};
      default:
        throw StateError('未知桥接类型: $type');
    }
  }

  Future<Map<String, dynamic>> _http(Map<String, dynamic> payload) async {
    final url = payload['url']?.toString() ?? '';
    if (url.isEmpty) throw StateError('URL 为空');

    final method = (payload['method']?.toString() ?? 'GET').toUpperCase();
    final timeout = Duration(
      milliseconds: (payload['timeout'] as num?)?.toInt() ?? 20000,
    );

    debugPrint('[UserApi] http $method $url');
    final request = await _client.openUrl(method, Uri.parse(url));
    request.followRedirects = true;
    request.maxRedirects = 8;

    final headers = payload['headers'];
    if (headers is Map) {
      headers.forEach((key, value) {
        try {
          request.headers.set(key.toString(), value.toString());
        } catch (_) {}
      });
    }

    final body = payload['body'];
    if (body != null) {
      final bytes = body is String
          ? utf8.encode(body)
          : base64Decode(body.toString());
      // 显式设置长度，避免部分接口拒绝 chunked 请求体。
      request.contentLength = bytes.length;
      request.add(bytes);
    }

    final response = await request.close().timeout(timeout);
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in response.timeout(timeout)) {
      total += chunk.length;
      if (total > 8 * 1024 * 1024) {
        throw const FileSystemException('响应超过 8MB，已中止');
      }
      builder.add(chunk);
    }

    final bytes = builder.takeBytes();
    final responseHeaders = <String, String>{};
    response.headers.forEach((name, values) {
      responseHeaders[name] = values.join(',');
    });

    debugPrint(
      '[UserApi] http $method $url -> ${response.statusCode} ${bytes.length}B',
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final preview = utf8
          .decode(bytes.take(200).toList(), allowMalformed: true)
          .replaceAll(RegExp(r'\s+'), ' ');
      debugPrint('[UserApi] http 非 2xx 响应: $preview');
    }

    return {
      'status': response.statusCode,
      'statusMessage': response.reasonPhrase,
      'headers': responseHeaders,
      'bodyBase64': base64Encode(bytes),
      'binary': payload['binary'] == true,
    };
  }

  void close() => _client.close(force: true);
}
