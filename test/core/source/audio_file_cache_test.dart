import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/source/audio_file_cache_service.dart';
import 'package:md3music/core/source/quality_map.dart';
import 'package:md3music/data/models/song.dart';

Song _song(String id) => Song(
      id: id,
      title: 'T$id',
      artist: 'A',
      album: 'Al',
      duration: const Duration(seconds: 200),
      isOnline: true,
    );

void main() {
  final svc = AudioFileCacheService.instance;
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('md3_audio_cache_test');
    svc.debugSetDir(tmp);
    await svc.setMaxBytes(AudioFileCacheService.kDefaultMaxBytes);
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  group('文件名 / 扩展名（纯逻辑）', () {
    test('prefixFor 稳定且按音质区分', () {
      final s = _song('nid-1');
      final p1 = svc.prefixFor(s, AudioQuality.standard);
      final p2 = svc.prefixFor(s, AudioQuality.standard);
      final p3 = svc.prefixFor(s, AudioQuality.flac);
      expect(p1, p2); // 同一首同一音质稳定
      expect(p1, isNot(p3)); // 音质不同需区分
      expect(p1, endsWith('_128'));
      expect(p3, endsWith('_flac'));
    });

    test('deriveExt 优先取直链后缀，否则按音质兜底', () {
      expect(svc.deriveExt('https://x/a.m4a?token=1', AudioQuality.high), 'm4a');
      expect(svc.deriveExt('https://x/a.flac', AudioQuality.standard), 'flac');
      // 无扩展名 / 未知扩展名 → 按音质兜底
      expect(svc.deriveExt('https://x/noext', AudioQuality.standard), 'mp3');
      expect(svc.deriveExt('https://x/noext', AudioQuality.flac), 'flac');
      expect(svc.deriveExt(null, AudioQuality.hires), 'flac');
    });
  });

  group('完整缓存判定 / 本地优先', () {
    test('无文件返回 null，存在正式文件返回 file://，忽略 .part/.mime', () {
      final s = _song('nid-2');
      final q = AudioQuality.high;
      expect(svc.fullyCachedFileUrl(s, q), isNull);

      // 旁路文件（下载中 / mime 记录）不算完整缓存
      final prefix = svc.prefixFor(s, q);
      File('${tmp.path}${Platform.pathSeparator}$prefix.mp3.part')
          .writeAsBytesSync([1, 2, 3]);
      File('${tmp.path}${Platform.pathSeparator}$prefix.mp3.mime')
          .writeAsStringSync('audio/mpeg');
      expect(svc.fullyCachedFileUrl(s, q), isNull);

      // 正式文件出现 → 命中
      final final1 =
          File('${tmp.path}${Platform.pathSeparator}$prefix.mp3')
            ..writeAsBytesSync(List.filled(1024, 7));
      final hit = svc.fullyCachedFileUrl(s, q);
      expect(hit, isNotNull);
      expect(hit, startsWith('file://'));
      expect(Uri.parse(hit!).toFilePath(), final1.path);

      // 空正式文件不算命中
      final1.deleteSync();
      File('${tmp.path}${Platform.pathSeparator}$prefix.mp3').createSync();
      expect(svc.fullyCachedFileUrl(s, q), isNull);
    });

    test('cacheFileFor 目录就绪即返回可写路径', () {
      final f = svc.cacheFileFor(_song('nid-3'), AudioQuality.high,
          'https://x/track.mp3?k=1');
      expect(f, isNotNull);
      expect(f!.path, contains(svc.prefixFor(_song('nid-3'), AudioQuality.high)));
      expect(f.path, endsWith('.mp3'));
    });
  });

  group('容量 / 清除 / LRU', () {
    test('cacheSizeBytes 仅统计正式文件', () async {
      File('${tmp.path}${Platform.pathSeparator}a_128.mp3')
          .writeAsBytesSync(List.filled(100, 1));
      File('${tmp.path}${Platform.pathSeparator}b_128.mp3.part')
          .writeAsBytesSync(List.filled(999, 1));
      expect(await svc.cacheSizeBytes(), 100);
    });

    test('clearAll 删除全部文件', () async {
      File('${tmp.path}${Platform.pathSeparator}a_128.mp3')
          .writeAsBytesSync([1]);
      File('${tmp.path}${Platform.pathSeparator}a_128.mp3.part')
          .writeAsBytesSync([1]);
      await svc.clearAll();
      expect(tmp.listSync(), isEmpty);
    });

    test('超过上限按最后修改时间淘汰最旧', () async {
      await svc.setMaxBytes(250); // 上限 250 字节
      final old = File('${tmp.path}${Platform.pathSeparator}old_128.mp3')
        ..writeAsBytesSync(List.filled(200, 1));
      final fresh = File('${tmp.path}${Platform.pathSeparator}fresh_128.mp3')
        ..writeAsBytesSync(List.filled(120, 1));
      // 把 old 的修改时间设为更早，确保 LRU 先删它
      final base = DateTime.now().subtract(const Duration(hours: 2));
      old.setLastModifiedSync(base);
      fresh.setLastModifiedSync(base.add(const Duration(hours: 1)));

      await svc.enforceMaxBytes();

      expect(old.existsSync(), isFalse); // 最旧的被淘汰
      expect(fresh.existsSync(), isTrue); // 较新的保留
    });
  });
}
