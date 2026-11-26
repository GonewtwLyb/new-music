import 'source_capabilities.dart';

/// 全项目唯一音质枚举。
///
/// 原定义在 `player_provider.dart`；迁到这里是为了让
/// `core/source` 不反向依赖 Provider 层。`player_provider.dart`
/// 通过 `export` 继续导出本枚举，原有 `show AudioQuality` 的 import 不受影响。
enum AudioQuality {
  standard('128', '标准音质'),
  high('320', '高音质'),
  flac('flac', '无损音质'),
  hires('high', 'Hi-Res'),
  viper('viper_tape', '蝰蛇母带');

  const AudioQuality(this.value, this.label);

  final String value;
  final String label;

  int get rank => index;

  /// 落雪脚本音质代号。
  String get scriptQuality => switch (this) {
        AudioQuality.standard => '128',
        AudioQuality.high => '320',
        AudioQuality.flac => 'flac',
        AudioQuality.hires => 'flac24bit',
        AudioQuality.viper => 'flac24bit',
      };
}

const Map<String, AudioQuality> _codeMap = {
  '128': AudioQuality.standard,
  'standard': AudioQuality.standard,
  '320': AudioQuality.high,
  'hq': AudioQuality.high,
  'high_quality': AudioQuality.high,
  'flac': AudioQuality.flac,
  'sq': AudioQuality.flac,
  'lossless': AudioQuality.flac,
  'high': AudioQuality.hires,
  'hires': AudioQuality.hires,
  'flac24bit': AudioQuality.hires,
  '24bit': AudioQuality.hires,
  'viper_tape': AudioQuality.viper,
  'viper': AudioQuality.viper,
};

AudioQuality? audioQualityFromCode(String? code) {
  if (code == null) return null;
  return _codeMap[code.trim().toLowerCase()];
}

AudioQuality? audioQualityFromScript(String? quality) {
  if (quality == null) return null;
  final q = quality.trim().toLowerCase();
  if (q == '128k') return AudioQuality.standard;
  if (q == '320k') return AudioQuality.high;
  if (q == 'flac24bit' || q == 'hires' || q == 'hi-res') {
    return AudioQuality.hires;
  }
  return _codeMap[q];
}

/// 真实档位显示：脚本返回 `flac24bit` 时不强行显示成酷狗的 `Hi-Res`。
String qualityDisplayLabel(String? code) {
  if (code == null || code.isEmpty) return '未知';
  return switch (code) {
    '128' || '128k' => '标准音质',
    '320' || '320k' => '高音质',
    'flac' => '无损音质',
    'high' => 'Hi-Res',
    'flac24bit' => '24bit 无损',
    'viper_tape' => '蝰蛇母带',
    _ => code,
  };
}

AudioQuality clampQuality(AudioQuality want, AudioQuality max) {
  return want.rank <= max.rank ? want : max;
}

/// 当前音源可展示/可选的音质档。
///
/// 换源模式没有 [Cap.vipQuality]，因此天然隐藏蝰蛇母带；
/// `viper/super` 不会出现在选择器里。
List<AudioQuality> availableAudioQualities(Set<Cap> caps) {
  final list = <AudioQuality>[
    AudioQuality.standard,
    AudioQuality.high,
    AudioQuality.flac,
    AudioQuality.hires,
  ];
  if (caps.contains(Cap.vipQuality)) list.add(AudioQuality.viper);
  return list;
}
