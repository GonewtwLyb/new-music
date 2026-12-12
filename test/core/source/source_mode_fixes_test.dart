import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/source/quality_map.dart';
import 'package:md3music/core/source/song_identity.dart';
import 'package:md3music/core/source/source_capabilities.dart';
import 'package:md3music/sources/script/script_models.dart';
import 'package:md3music/sources/script/script_repository.dart';
import 'package:md3music/sources/script/script_source.dart';

ScriptSource _makeSource() {
  final now = DateTime(2026, 1, 1);
  return ScriptSource(
    manifest: ScriptManifest(
      id: 'demo',
      name: 'Demo',
      fileName: 'demo.js',
      author: '',
      version: '1',
      description: '',
      capabilities: const {Cap.songUrl},
      qualities: const ['flac', '320k', '128k'],
      enabled: true,
      importedAt: now,
      updatedAt: now,
    ),
    repository: ScriptRepository(),
  );
}

void main() {
  group('quality_map', () {
    test('audioQualityFromScript 覆盖落雪代号', () {
      expect(audioQualityFromScript('128k'), AudioQuality.standard);
      expect(audioQualityFromScript('320k'), AudioQuality.high);
      expect(audioQualityFromScript('flac'), AudioQuality.flac);
      expect(audioQualityFromScript('flac24bit'), AudioQuality.hires);
      expect(audioQualityFromScript('hi-res'), AudioQuality.hires);
      expect(audioQualityFromScript('bad'), isNull);
      expect(audioQualityFromScript(null), isNull);
    });

    test('audioQualityFromCode 覆盖酷狗代号', () {
      expect(audioQualityFromCode('128'), AudioQuality.standard);
      expect(audioQualityFromCode('hq'), AudioQuality.high);
      expect(audioQualityFromCode('lossless'), AudioQuality.flac);
      expect(audioQualityFromCode('flac24bit'), AudioQuality.hires);
      expect(audioQualityFromCode('viper_tape'), AudioQuality.viper);
      expect(audioQualityFromCode('unknown'), isNull);
    });

    test('scriptQuality 落到落雪档位代号', () {
      expect(AudioQuality.standard.scriptQuality, '128');
      expect(AudioQuality.high.scriptQuality, '320');
      expect(AudioQuality.flac.scriptQuality, 'flac');
      expect(AudioQuality.hires.scriptQuality, 'flac24bit');
    });

    test('rank 单调，clampQuality 不超过上限', () {
      expect(AudioQuality.flac.rank, greaterThan(AudioQuality.high.rank));
      expect(AudioQuality.hires.rank, greaterThan(AudioQuality.flac.rank));
      expect(clampQuality(AudioQuality.hires, AudioQuality.flac),
          AudioQuality.flac);
      expect(clampQuality(AudioQuality.high, AudioQuality.hires),
          AudioQuality.high);
    });

    test('availableAudioQualities 无 vipQuality 时隐藏蝰蛇母带', () {
      final plain = availableAudioQualities(const {Cap.songUrl});
      expect(plain, isNot(contains(AudioQuality.viper)));
      final withVip = availableAudioQualities(const {Cap.vipQuality});
      expect(withVip, contains(AudioQuality.viper));
    });
  });

  group('song_identity 编解码', () {
    test('encodeScriptId + tryParse 往返', () {
      final id = SongIdentity.encodeScriptId('kw', 'hash/123=abc');
      expect(id.startsWith(SongIdentity.scriptPrefix), isTrue);
      final parsed = SongIdentity.tryParse(id);
      expect(parsed, isNotNull);
      expect(parsed!.platform, 'kw');
      expect(parsed.rawId, 'hash/123=abc');
    });

    test('非脚本 id 解析为 null', () {
      expect(SongIdentity.tryParse('kugou::12345'), isNull);
      expect(SongIdentity.tryParse(''), isNull);
      expect(SongIdentity.tryParse('script::kw'), isNull);
    });

    test('toScriptInfo 带上 source/hash', () {
      const identity = SongIdentity(
        platform: 'kw',
        rawId: 'h1',
        name: 'N',
        singer: 'S',
        album: 'A',
        duration: Duration(seconds: 10),
      );
      final info = identity.toScriptInfo('demo');
      expect(info['source'], 'demo');
      expect(info['hash'], 'h1');
      expect(info['duration'], 10);
    });
  });

  group('脚本取链降档', () {
    test('历史脚本从所选逐级向下 flac→320→128', () {
      expect(ScriptSource.legacyQualityCodesForTest('flac'),
          ['flac', '320', '128']);
      expect(ScriptSource.legacyQualityCodesForTest('flac24bit'),
          ['flac24bit', 'flac', '320', '128']);
      expect(ScriptSource.legacyQualityCodesForTest('128'), ['128']);
      // 未知代号原样返回，交给上层跨源回落。
      expect(ScriptSource.legacyQualityCodesForTest('weird'), ['weird']);
    });

    test('落雪源降档只保留该源声明的档位', () {
      final source = _makeSource();
      source.applyProbeForTest({
        'lx': {
          'sources': {
            'kw': {
              'name': '酷我',
              'actions': ['musicUrl'],
              'qualitys': ['128k', '320k', 'flac', 'flac24bit'],
            },
          },
        },
      });
      expect(source.isLxForTest, isTrue);
      expect(source.lxQualityForTest(AudioQuality.hires, 'kw'), 'flac24bit');
      expect(
        source.lxCandidateQualitiesForTest(AudioQuality.flac, 'kw'),
        ['flac', '320k', '128k'],
      );
    });
  });

  group('_applyProbe 能力探测', () {
    test('落雪源仅探测取链/歌词/封面', () {
      final source = _makeSource();
      source.applyProbeForTest({
        'lx': {
          'sources': {
            'kg': {
              'name': '酷狗',
              'actions': ['musicUrl', 'lyric', 'pic', 'search'],
              'qualitys': ['flac'],
            },
          },
        },
      });
      expect(source.isLxForTest, isTrue);
      expect(
        source.runtimeCapsForTest,
        {Cap.songUrl, Cap.lyric, Cap.cover},
      );
    });

    test('历史脚本按函数名推断能力', () {
      final source = _makeSource();
      source.applyProbeForTest({
        'functions': ['search', 'getMusicUrl', 'getMusicLyric', 'getRank'],
      });
      expect(source.isLxForTest, isFalse);
      expect(
        source.runtimeCapsForTest,
        containsAll(<Cap>{Cap.search, Cap.songUrl, Cap.lyric, Cap.rankList}),
      );
    });

    test('空探测结果不破坏已有能力', () {
      final source = _makeSource();
      source.applyProbeForTest({
        'functions': ['search', 'getMusicUrl'],
      });
      final before = source.runtimeCapsForTest.toSet();
      source.applyProbeForTest({'functions': <String>[]});
      expect(source.runtimeCapsForTest, before);
    });
  });
}
