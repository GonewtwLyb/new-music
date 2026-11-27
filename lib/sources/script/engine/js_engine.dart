import 'dart:async';
import 'dart:convert';
import 'dart:io' show ZLibCodec;

import 'package:flutter/foundation.dart';
import 'package:flutter_js/flutter_js.dart';

import '../../../core/source/music_source.dart';
import 'preload_script.dart';
import 'user_api.dart';

/// QuickJS 封装：懒启动、消息桥、Promise 调用、探测。
///
/// 关键点：
/// * QuickJS 的微任务（Promise 回调）不会自动推进，这里用定时器持续
///   调用 `executePendingJob()` 泵事件循环，否则所有 await/Promise 都会卡住。
/// * 调用结果通过 JS 侧 `sendMessage('md3', ...)` 回传（type=invokeResult），
///   由 Dart 侧 Completer 完成，避免 `evaluateAsync` 假异步的问题。
class JsEngine {
  JsEngine({required this.bridge});

  static const Duration _invokeTimeout = Duration(seconds: 30);
  static const Duration _pumpInterval = Duration(milliseconds: 8);

  final UserApiBridge bridge;
  JavascriptRuntime? _runtime;
  Timer? _pump;
  bool _disposed = false;
  int _seq = 0;
  final Map<int, Completer<dynamic>> _pending = {};

  Future<void> start() async {
    if (_disposed) throw const SourceException('JS 引擎已释放');
    if (_runtime != null) return;
    // 不用内置 fetch/xhr（异步加载 polyfill 会和脚本加载抢执行时序），
    // 脚本的 HTTP 请求统一走 Dart 侧 bridge。
    final runtime = getJavascriptRuntime(xhr: false);
    runtime.onMessage('md3', _onMessage);
    _installSyncChannel(runtime);
    _runtime = runtime;
    _pump = Timer.periodic(_pumpInterval, (_) => _tick());
    await eval(kUserApiPreloadScript, name: 'md3-user-api.js');
  }

  void _tick() {
    final runtime = _runtime;
    if (runtime == null || _disposed) return;
    try {
      runtime.executePendingJob();
    } catch (e) {
      debugPrint('[JsEngine] 推进微任务失败: $e');
    }
  }

  /// 同步桥，仅给 `lx.utils.zlib` 用。
  ///
  /// 落雪脚本把 zlib 当同步 API（返回 Buffer）调用，而普通 bridge 是 Promise。
  /// 这里利用 flutter_js 的 `sendMessage` 同步回调，把结果字符串直接返回给 JS。
  void _installSyncChannel(JavascriptRuntime runtime) {
    final channels = JavascriptRuntime
        .channelFunctionsRegistered[runtime.getEngineInstanceId()];
    channels?['md3sync'] = (dynamic args) {
      if (args is! Map) return '';
      final type = args['type']?.toString() ?? '';
      final payload = args['payload'];
      if (payload is! Map) return '';
      try {
        final data = base64Decode(payload['data']?.toString() ?? '');
        if (type == 'zlibInflate') {
          return base64Encode(_inflate(data));
        }
        if (type == 'zlibDeflate') {
          return base64Encode(const ZLibCodec().encode(data));
        }
      } catch (e) {
        return 'error:$e';
      }
      return '';
    };
  }

  /// zlib / gzip / raw deflate 依次尝试，兼容不同音源的上游数据。
  List<int> _inflate(List<int> data) {
    try {
      return const ZLibCodec().decode(data);
    } catch (_) {}
    try {
      return const ZLibCodec(gzip: true).decode(data);
    } catch (_) {}
    return const ZLibCodec(raw: true).decode(data);
  }

  Future<void> eval(String code, {String? name}) async {
    final runtime = _runtime;
    if (runtime == null) throw const SourceException('JS 引擎未启动');
    final result = runtime is QuickJsRuntime2
        ? runtime.evaluate(code, name: name)
        : runtime.evaluate(code, sourceUrl: name);
    if (result.isError) {
      throw SourceException(result.stringResult);
    }
  }

  /// 调用脚本自身的函数（历史脚本契约）。
  Future<dynamic> invoke(String name, List<Object?> args) {
    return _start('legacy', {'name': name, 'args': args});
  }

  /// 调用落雪（LX）自定义音源：action = musicUrl / lyric / pic。
  Future<dynamic> lxInvoke({
    required String action,
    required String source,
    required Map<String, dynamic> musicInfo,
    String? quality,
  }) {
    return _start('lx', {
      'action': action,
      'source': source,
      'musicInfo': musicInfo,
      'quality': quality,
    });
  }

  Future<dynamic> _start(String kind, Map<String, dynamic> payload) async {
    final runtime = _runtime;
    if (runtime == null) throw const SourceException('JS 引擎未启动');
    if (_disposed) throw const SourceException('JS 引擎已释放');

    final id = ++_seq;
    final completer = Completer<dynamic>();
    _pending[id] = completer;

    final code =
        '__md3StartInvoke($id, ${jsonEncode(kind)}, ${jsonEncode(payload)})';
    final result = runtime.evaluate(code);
    if (result.isError) {
      _pending.remove(id);
      throw SourceException(result.stringResult);
    }

    try {
      return await completer.future.timeout(_invokeTimeout);
    } on TimeoutException {
      _pending.remove(id);
      throw const SourceException('脚本调用超时');
    }
  }

  Future<Map<String, dynamic>> probe() async {
    final runtime = _runtime;
    if (runtime == null) throw const SourceException('JS 引擎未启动');
    final result = runtime.evaluate('JSON.stringify(__md3Probe())');
    if (result.isError) {
      throw SourceException(result.stringResult);
    }
    final decoded = jsonDecode(result.stringResult);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : {};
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

    final type = data['type']?.toString() ?? '';
    if (type == 'invokeResult') {
      final id = (data['id'] as num?)?.toInt();
      final completer = id == null ? null : _pending.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (data['ok'] == true) {
        completer.complete(data['data']);
      } else {
        completer.completeError(
          SourceException(data['error']?.toString() ?? '脚本执行失败'),
        );
      }
      return;
    }

    final id = (data['id'] as num?)?.toInt();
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
    if (_disposed) return;
    final encoded = jsonEncode(payload ?? <String, dynamic>{});
    // sendMessage 是同步回调，直接在当前调用栈里再 evaluate 会重入 JS，
    // 因此推迟到微任务，等本次 JS 执行栈退出后再回填结果。
    scheduleMicrotask(() {
      final runtime = _runtime;
      if (runtime == null || _disposed) return;
      try {
        final result = runtime.evaluate(
          '__md3BridgeResolve($id, ${ok ? 'true' : 'false'}, $encoded)',
        );
        if (result.isError) {
          debugPrint('[JsEngine] 回填结果失败: ${result.stringResult}');
        }
      } catch (e) {
        debugPrint('[JsEngine] 回填结果异常: $e');
      }
    });
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pump?.cancel();
    _pump = null;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(const SourceException('JS 引擎已释放'));
      }
    }
    _pending.clear();
    try {
      _runtime?.dispose();
    } catch (_) {}
    _runtime = null;
    bridge.close();
  }
}
