import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../data/models/song.dart';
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
  static Future<String?> download(Song song) async {
    if (_active.contains(song.id)) return null;
    _active.add(song.id);
    try {
      final resolved = await SourceManager.instance
          .resolveSongUrl(song, SourceManager.instance.maxSupportedQuality)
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
