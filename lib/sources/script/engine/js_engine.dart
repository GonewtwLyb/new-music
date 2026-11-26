import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_js/flutter_js.dart';

import '../../../core/source/music_source.dart';
import 'preload_script.dart';
import 'user_api.dart';

/// QuickJS 封装：懒启动、消息桥、Promise 调用、探测。
class JsEngine {
  JsEngine({required this.bridge});

  final UserApiBridge bridge;
  JavascriptRuntime? _runtime;
  bool _disposed = false;

  Future<void> start() async {
    if (_disposed) throw const SourceException('JS 引擎已释放');
    if (_runtime != null) return;
    final runtime = getJavascriptRuntime();
    runtime.onMessage('md3', _onMessage);
    _runtime = runtime;
    await eval(kUserApiPreloadScript, sourceUrl: 'md3-user-api.js');
  }

  Future<void> eval(String code, {String? sourceUrl}) async {
    final runtime = _runtime;
    if (runtime == null) throw const SourceException('JS 引擎未启动');
    final result = runtime.evaluate(code, sourceUrl: sourceUrl);
    if (result.isError) {
      throw SourceException(result.stringResult);
    }
  }

  Future<dynamic> invoke(String name, List<Object?> args) async {
    final runtime = _runtime;
    if (runtime == null) throw const SourceException('JS 引擎未启动');

    final code = '''
(async () => {
  try {
    const r = await __md3Invoke(${jsonEncode(name)}, ${jsonEncode(args)});
    return JSON.stringify({ ok: true, data: r === undefined ? null : r });
  } catch (e) {
    return JSON.stringify({ ok: false, error: (e && e.message) || String(e) });
  }
})()
''';

    final result = await runtime
        .evaluateAsync(code)
        .timeout(const Duration(seconds: 15));
    if (result.isError) {
      throw SourceException(result.stringResult);
    }
    final decoded = jsonDecode(result.stringResult);
    if (decoded is! Map) {
      throw const SourceException('脚本返回值不是 JSON');
    }
    if (decoded['ok'] != true) {
      throw SourceException(decoded['error']?.toString() ?? '脚本执行失败');
    }
    return decoded['data'];
  }

  Future<Map<String, dynamic>> probe() async {
    final runtime = _runtime;
    if (runtime == null) throw const SourceException('JS 引擎未启动');
    final result = runtime.evaluate('JSON.stringify(__md3Probe())');
    if (result.isError) {
      throw SourceException(result.stringResult);
    }
    final decoded = jsonDecode(result.stringResult);
    return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
  }

  void _onMessage(dynamic args) {
    dynamic raw = args;
    if (args is List && args.length == 1) raw = args.first;

    Map<String, dynamic>? data;
    if (raw is String) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) data = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    } else if (raw is Map) {
      data = Map<String, dynamic>.from(raw);
    }
    if (data == null) return;

    final id = (data['id'] as num?)?.toInt();
    final type = data['type']?.toString() ?? '';
    if (id == null || type.isEmpty) return;

    final payload = data['payload'] is Map
        ? Map<String, dynamic>.from(data['payload'] as Map)
        : <String, dynamic>{};

    unawaited(_dispatch(id, type, payload));
  }

  Future<void> _dispatch(
    int id,
    String type,
    Map<String, dynamic> payload,
  ) async {
    try {
      final result = await bridge.handle(type, payload);
      _resolve(id, true, result);
    } catch (e) {
      debugPrint('[JsEngine] bridge $type 失败: $e');
      _resolve(id, false, {'error': e.toString()});
    }
  }

  void _resolve(int id, bool ok, Object? payload) {
    final runtime = _runtime;
    if (runtime == null || _disposed) return;
    final encoded = jsonEncode(payload ?? <String, dynamic>{});
    runtime.evaluate('__md3BridgeResolve($id, ${ok ? 'true' : 'false'}, $encoded)');
  }

  Future<void> dispose() async {
    _disposed = true;
    try {
      _runtime?.dispose();
    } catch (_) {}
    _runtime = null;
    bridge.close();
  }
}
