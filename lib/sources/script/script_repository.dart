import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/source/music_source.dart';
import '../../core/source/source_mode.dart';
import '../../data/repositories/settings_repository.dart';
import 'script_models.dart';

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
