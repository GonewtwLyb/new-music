import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../data/models/song.dart';
import '../../data/repositories/settings_repository.dart';
import '../source/quality_map.dart';
import '../source/source_manager.dart';

/// 歌曲下载：解析播放链接后保存到本机。
///
/// 酷狗歌曲与换源（脚本）歌曲共用：链接统一由 [SourceManager.resolveSongUrl]
/// 解析，换源模式下自动走自定义脚本或内置平台，因此不需要额外的下载源。
class SongDownloadService {
  SongDownloadService._();

  static final Set<String> _active = <String>{};

  /// 该歌曲是否正在下载（用于避免重复点击）。
  static bool isDownloading(String songId) => _active.contains(songId);

  /// 下载并保存歌曲，返回保存后的文件路径；失败返回 null。
  ///
  /// [quality] 为空时按下载设置（未设置则跟随当前音源最高音质）。
  static Future<String?> download(Song song, {AudioQuality? quality}) async {
    if (_active.contains(song.id)) return null;
    _active.add(song.id);
    try {
      final want = quality ?? await resolveDownloadQuality();
      final resolved = await SourceManager.instance
          .resolveSongUrl(song, want)
          .timeout(const Duration(seconds: 40));
      if (resolved == null || resolved.url.isEmpty) return null;

      final dir = await _targetDirectory();
      final file = File(
        '${dir.path}${Platform.pathSeparator}${_fileName(song, resolved.url)}',
      );
      if (await file.exists() && await file.length() > 0) return file.path;

      final client = http.Client();
      try {
        final request = http.Request('GET', Uri.parse(resolved.url));
        request.headers.addAll({
          'User-Agent': 'Mozilla/5.0',
          ...?resolved.headers,
        });
        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 30));
        if (response.statusCode != 200) return null;
        await response.stream.pipe(file.openWrite());
      } finally {
        client.close();
      }
      return file.path;
    } catch (_) {
      return null;
    } finally {
      _active.remove(song.id);
    }
  }

  /// 下载设置里选择的音质；未设置时跟随当前音源最高音质。
  static Future<AudioQuality> resolveDownloadQuality() async {
    final fallback = SourceManager.instance.maxSupportedQuality;
    final raw = await SettingsRepository().getDownloadQuality();
    if (raw == null || raw.isEmpty) return fallback;
    for (final quality in AudioQuality.values) {
      if (quality.value == raw) return quality;
    }
    return fallback;
  }

  /// 下载目录绝对路径（设置页展示用）。
  static Future<String> targetDirectoryPath() async =>
      (await _targetDirectory()).path;

  /// 批量下载：顺序执行，逐首回调进度；[isCancelled] 返回 true 时停止。
  static Future<BatchDownloadResult> downloadMany(
    List<Song> songs, {
    void Function(int completed, int total, Song song, bool ok)? onProgress,
    bool Function()? isCancelled,
  }) async {
    var succeeded = 0;
    var failed = 0;
    final total = songs.length;
    for (var index = 0; index < total; index++) {
      if (isCancelled?.call() ?? false) break;
      final song = songs[index];
      final path = await download(song);
      final ok = path != null;
      if (ok) {
        succeeded++;
      } else {
        failed++;
      }
      onProgress?.call(index + 1, total, song, ok);
    }
    return BatchDownloadResult(succeeded: succeeded, failed: failed);
  }

  /// 已下载文件列表（按修改时间倒序），供「下载管理」页展示。
  static Future<List<DownloadedFile>> listDownloaded() async {
    final dir = await _targetDirectory();
    if (!await dir.exists()) return const [];
    final files = <DownloadedFile>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        final stat = await entity.stat();
        files.add(
          DownloadedFile(
            name: entity.uri.pathSegments.isNotEmpty
                ? entity.uri.pathSegments.last
                : entity.path,
            path: entity.path,
            sizeBytes: stat.size,
            modified: stat.modified,
          ),
        );
      } catch (_) {
        // 单个文件读取失败不影响整体列表。
      }
    }
    files.sort((a, b) => b.modified.compareTo(a.modified));
    return files;
  }

  /// 删除单个已下载文件。
  static Future<void> deleteDownloaded(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  /// 清空下载目录内的全部文件。
  static Future<void> clearAllDownloaded() async {
    final dir = await _targetDirectory();
    if (!await dir.exists()) return;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        try {
          await entity.delete();
        } catch (_) {
          // 忽略占用中的文件。
        }
      }
    }
  }

  /// Android 优先用应用外部目录（文件管理器可访问），其余平台用文档目录。
  static Future<Directory> _targetDirectory() async {
    Directory base;
    if (Platform.isAndroid) {
      base = await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
    } else {
      base = await getApplicationDocumentsDirectory();
    }
    final dir = Directory('${base.path}${Platform.pathSeparator}Music');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static String _extension(String url) {
    final path = Uri.tryParse(url)?.path ?? '';
    final dot = path.lastIndexOf('.');
    if (dot >= 0 && dot < path.length - 1) {
      final ext = path.substring(dot + 1).toLowerCase();
      if (ext.length <= 5 && RegExp(r'^[a-z0-9]+$').hasMatch(ext)) return ext;
    }
    return 'mp3';
  }

  static String _fileName(Song song, String url) {
    final raw = '${song.title} - ${song.artist}';
    final safe = raw.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    final name = safe.isEmpty ? 'song_${song.id.hashCode}' : safe;
    return '$name.${_extension(url)}';
  }
}

/// 已下载文件信息。
class DownloadedFile {
  const DownloadedFile({
    required this.name,
    required this.path,
    required this.sizeBytes,
    required this.modified,
  });

  final String name;
  final String path;
  final int sizeBytes;
  final DateTime modified;
}

/// 批量下载结果统计。
class BatchDownloadResult {
  const BatchDownloadResult({required this.succeeded, required this.failed});

  final int succeeded;
  final int failed;
}
