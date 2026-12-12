import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:meta/meta.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/source/music_source.dart';
import '../../core/source/source_mode.dart';
import '../../data/repositories/settings_repository.dart';
import 'script_models.dart';

/// 订阅列表里的一条在线音源（参考落雪的「音源订阅」结构）。
class OnlineSourceEntry {
  final String name;
  final String url;
  const OnlineSourceEntry(this.name, this.url);
}

/// 脚本持久化：正文落 app support 目录，索引落 SharedPreferences。
class ScriptRepository {
  static const String _indexKey = 'settings_script_index_v1';
  static const int _maxScriptBytes = 1024 * 1024;

  final SettingsRepository _settings = SettingsRepository();

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/source_scripts');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _file(String id) async {
    final dir = await _dir();
    return File('${dir.path}/$id.js');
  }

  Future<List<ScriptManifest>> listScripts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_indexKey) ?? const [];
    final list = <ScriptManifest>[];
    for (final item in raw) {
      try {
        final json = jsonDecode(item);
        if (json is Map<String, dynamic>) {
          list.add(ScriptManifest.fromJson(json));
        }
      } catch (_) {}
    }
    list.sort((a, b) => b.importedAt.compareTo(a.importedAt));
    return list;
  }

  Future<void> _writeIndex(List<ScriptManifest> scripts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _indexKey,
      scripts.map((s) => jsonEncode(s.toJson())).toList(),
    );
  }

  Future<ScriptManifest> importScript({
    required String code,
    required String fileName,
  }) async {
    if (code.trim().isEmpty) {
      throw const SourceException('脚本内容为空');
    }
    final bytes = utf8.encode(code);
    if (bytes.length > _maxScriptBytes) {
      throw const SourceException('脚本超过 1MB，已拒绝导入');
    }

    final id = sha1.convert(bytes).toString().substring(0, 12);
    final manifest = ScriptManifest.fromCode(
      id: id,
      code: code,
      fileName: fileName,
    );
    final file = await _file(id);
    await file.writeAsString(code, flush: true);

    final list = await listScripts();
    list.removeWhere((item) => item.id == id);
    list.add(manifest);
    await _writeIndex(list);
    return manifest;
  }

  Future<ScriptManifest?> importFromPicker() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JavaScript', extensions: ['js', 'txt']),
      ],
    );
    if (file == null) return null;
    final code = await file.readAsString();
    return importScript(code: code, fileName: file.name);
  }

  Future<String> readCode(String id) async {
    final file = await _file(id);
    if (!await file.exists()) {
      throw const SourceException('脚本文件不存在，请重新导入');
    }
    return file.readAsString();
  }

  /// 在线导入（参考落雪）：抓取 [url] 内容并导入。
  ///
  /// 直接返回 `.js` 脚本源码则导入单条；返回 JSON 订阅列表
  /// （`[{name,url}, ...]` 或 `{sources:[{name,url}]}`）则逐项抓取并导入，
  /// 返回成功导入的列表。
  Future<List<ScriptManifest>> importFromUrl(String url) async {
    final link = url.trim();
    if (link.isEmpty) throw const SourceException('请输入音源链接');
    if (!link.startsWith('http://') && !link.startsWith('https://')) {
      throw const SourceException('仅支持 http/https 链接');
    }
    final resp = await http
        .get(Uri.parse(link), headers: const {'User-Agent': 'md3Music'})
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      throw SourceException('在线导入失败：HTTP ${resp.statusCode}');
    }
    final body = utf8.decode(resp.bodyBytes, allowMalformed: true).trim();
    if (body.isEmpty) throw const SourceException('链接返回内容为空');

    final subs = parseSubscription(body);
    if (subs != null && subs.isNotEmpty) {
      final out = <ScriptManifest>[];
      for (final entry in subs) {
        if (entry.url.isEmpty) continue;
        try {
          final r = await http
              .get(Uri.parse(entry.url),
                  headers: const {'User-Agent': 'md3Music'})
              .timeout(const Duration(seconds: 20));
          if (r.statusCode != 200) continue;
          final code = utf8.decode(r.bodyBytes, allowMalformed: true);
          if (code.trim().isEmpty) continue;
          final fileName =
              entry.name.isEmpty ? fileNameFromUrl(entry.url) : entry.name;
          out.add(await importScript(code: code, fileName: fileName));
        } catch (_) {
          // 单条失败跳过，保证订阅其余项可用。
        }
      }
      if (out.isEmpty) throw const SourceException('订阅源中没有可导入的有效脚本');
      return out;
    }

    return [await importScript(code: body, fileName: fileNameFromUrl(link))];
  }

  /// 把 URL 路径末段作为文件名（用于展示与缺省名）。
  @visibleForTesting
  String fileNameFromUrl(String url) {
    try {
      final seg = Uri.parse(url).pathSegments.where((s) => s.isNotEmpty).last;
      if (seg.isNotEmpty) {
        return seg.endsWith('.js') || seg.endsWith('.txt') ? seg : '$seg.js';
      }
    } catch (_) {}
    return 'online-source.js';
  }

  /// 解析订阅列表 JSON；不是 JSON 列表（即普通脚本）时返回 null。
  @visibleForTesting
  List<OnlineSourceEntry>? parseSubscription(String body) {
    if (!body.startsWith('[') && !body.startsWith('{')) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    List? rawList;
    if (decoded is List) {
      rawList = decoded;
    } else if (decoded is Map && decoded['sources'] is List) {
      rawList = decoded['sources'] as List;
    }
    if (rawList == null) return null;
    final entries = <OnlineSourceEntry>[];
    for (final item in rawList) {
      if (item is Map) {
        final u = item['url']?.toString() ?? '';
        final n = item['name']?.toString() ?? '';
        if (u.isNotEmpty) entries.add(OnlineSourceEntry(n, u));
      }
    }
    return entries;
  }

  /// 编辑音源：用 [code] 替换 [oldId] 脚本，保留启用状态并迁移激活态。
  ///
  /// id 取自代码内容哈希，编辑后 id 会变；这里删除旧条目/旧文件、写入新条目，
  /// 旧脚本若处于启用/激活则原样迁移到新脚本。
  Future<ScriptManifest> updateScript(
    String oldId, {
    required String code,
    required String fileName,
  }) async {
    if (code.trim().isEmpty) throw const SourceException('脚本内容为空');
    final bytes = utf8.encode(code);
    if (bytes.length > _maxScriptBytes) {
      throw const SourceException('脚本超过 1MB，已拒绝保存');
    }

    final list = await listScripts();
    final old = list.where((s) => s.id == oldId).firstOrNull;
    if (old == null) throw const SourceException('原音源不存在，无法编辑');

    final newId = sha1.convert(bytes).toString().substring(0, 12);
    final manifest = ScriptManifest.fromCode(
      id: newId,
      code: code,
      fileName: fileName,
    ).copyWith(enabled: old.enabled);

    final newFile = await _file(newId);
    await newFile.writeAsString(code, flush: true);

    // 代码有变化（id 改变）时才删旧文件，避免误删刚写入的同一文件。
    if (newId != oldId) {
      final oldFile = await _file(oldId);
      if (await oldFile.exists()) await oldFile.delete();
    }

    list.removeWhere((item) => item.id == oldId || item.id == newId);
    list.add(manifest);
    await _writeIndex(list);

    // 激活态迁移：编辑的是当前激活脚本时指向新 id。
    final active = await _settings.getActiveScriptId();
    if (active == oldId) await _settings.setActiveScriptId(newId);
    return manifest;
  }

  Future<void> deleteScript(String id) async {
    final file = await _file(id);
    if (await file.exists()) await file.delete();
    final list = await listScripts();
    list.removeWhere((item) => item.id == id);
    await _writeIndex(list);
    if (await _settings.getActiveScriptId() == id) {
      await _settings.setActiveScriptId('');
    }
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final list = await listScripts();
    for (var i = 0; i < list.length; i++) {
      if (list[i].id == id) {
        list[i] = list[i].copyWith(enabled: enabled);
      }
    }
    await _writeIndex(list);
  }

  Future<ScriptManifest?> getActive() async {
    final id = await _settings.getActiveScriptId();
    final list = await listScripts();
    if (id == null || id.isEmpty) {
      return list.where((s) => s.enabled).firstOrNull;
    }
    return list.where((s) => s.id == id).firstOrNull;
  }

  Future<void> setMode(SourceMode mode) => _settings.setSourceMode(mode.name);
}
