import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 播放器侧「可丢数据」的 JSON 快照缓存（评论首屏、歌曲弹幕、换源 hash 解析结果）。
///
/// 与 `local_danmaku_store.dart` 的 LocalDanmakuStore **刻意不复用**：
/// - 那边存的是用户自己发的弹幕，属于「用户数据」，绝不能丢；
/// - 这里存的是远端数据的**本地副本**，丢了只是重新拉一次网络。
///
/// 落盘布局：`<getApplicationSupportDirectory()>/player_snapshot/<bucket>/<key>.json`，
/// 一个 bucket 一个子目录，一个 key 一个文件；不使用缓存目录 —— 首屏快照放在
/// 系统缓存目录会被随时清空，达不到「秒开」的目的。
///
/// 所有 IO 一律 try/catch 静默失败：缓存故障绝不能冒泡成评论/播放链路的异常。
class PlayerSnapshotCache {
  PlayerSnapshotCache._();

  /// 全局单例：调用方全是 UI / 播放链路，不存在「按实例换存储根」的需求。
  static final PlayerSnapshotCache instance = PlayerSnapshotCache._();

  /// 内存第一层缓存（`bucket/key` → 已解析的 JSON）。
  ///
  /// 上限 [_memoryLimit]：评论/弹幕快照单个并不小，长会话里不该无限囤。
  /// Map 保持插入顺序，超限时淘汰最久未写入的一条（够用且无额外依赖）。
  final Map<String, Map<String, dynamic>> _memory = {};

  static const int _memoryLimit = 64;

  /// 存储根目录的解析结果合流：`path_provider` 的平台通道只走一次。
  Future<Directory?>? _rootFuture;

  /// 读快照；未命中 / 文件损坏 / 平台通道不可用时返回 null。
  Future<Map<String, dynamic>?> read(String bucket, String key) async {
    final id = _idOf(bucket, key);
    final cached = _memory[id];
    if (cached != null) return cached;
    try {
      final file = await _fileFor(bucket, key);
      if (file == null || !await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final data = decoded.cast<String, dynamic>();
      _remember(id, data);
      return data;
    } catch (_) {
      // 半写入 / 外部改动导致的坏文件：视为「没有缓存」，下次请求重新拉。
      return null;
    }
  }

  /// 写快照（先更新内存，再尽力落盘）。
  Future<void> write(String bucket, String key, Map<String, dynamic> data) async {
    _remember(_idOf(bucket, key), data);
    try {
      final file = await _fileFor(bucket, key, createParent: true);
      if (file == null) return;
      // 先写临时文件再 rename，避免写入中途被杀留下半截 JSON
      // （与 `LocalDanmakuStore.replaceAll` 同一手法）。
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(data), flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      // 写失败只是少一次秒开，下一次请求照常走网络。
    }
  }

  /// 删除快照（内存 + 磁盘）。
  Future<void> remove(String bucket, String key) async {
    _memory.remove(_idOf(bucket, key));
    try {
      final file = await _fileFor(bucket, key);
      if (file != null && await file.exists()) await file.delete();
    } catch (_) {
      // 删不掉的文件下次写入时会被覆盖，不必向上抛。
    }
  }

  String _idOf(String bucket, String key) =>
      '${_sanitize(bucket)}/${_sanitize(key)}';

  void _remember(String id, Map<String, dynamic> data) {
    // 重新插入到队尾，等价于「这次刚用过」。
    _memory.remove(id);
    _memory[id] = data;
    if (_memory.length > _memoryLimit) {
      _memory.remove(_memory.keys.first);
    }
  }

  /// 解析目标文件路径；`createParent` 为 true 时顺带建出 bucket 目录。
  Future<File?> _fileFor(
    String bucket,
    String key, {
    bool createParent = false,
  }) async {
    final root = await _root();
    if (root == null) return null;
    final dir = Directory('${root.path}/${_sanitize(bucket)}');
    if (createParent) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/${_sanitize(key)}.json');
  }

  Future<Directory?> _root() async {
    final pending = _rootFuture ??= _resolveRoot();
    return pending;
  }

  Future<Directory?> _resolveRoot() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory('${support.path}/player_snapshot');
    } catch (_) {
      // 测试 / 平台通道缺失：退化成「只用内存缓存」，调用方无需区分。
      return null;
    }
  }

  /// 只保留 `[A-Za-z0-9_.-]`，其余替换为 `_`。
  ///
  /// 比 `LocalDanmakuStore._sanitize` 多放行 `.`：评论/弹幕的 key 常带
  /// `hash::<durationMs>` 这类形态，保留 `.` 不会产生歧义，也更便于排查。
  /// 同时保证 `:` `?` `*` 这些 Windows 非法文件名字符不会让落盘直接失败。
  static String _sanitize(String key) {
    final cleaned = key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return cleaned.isEmpty ? '_' : cleaned;
  }
}
