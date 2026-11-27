/// 落雪（LX）内置平台。
///
/// 换源模式下，搜索 / 排行榜 / 歌单这些「目录」能力由这里的内置平台模块提供，
/// 自定义脚本仍然只负责取链、歌词与封面（与 LX 的分工一致）。
enum LxPlatform {
  /// 酷我
  kuwo,

  /// 酷狗（复用 App 内置的本地酷狗服务）
  kugou,

  /// QQ 音乐
  qq,

  /// 网易云音乐
  netease,

  /// 咪咕音乐
  migu,
}

extension LxPlatformInfo on LxPlatform {
  /// 与落雪 `musicInfo.source` 对齐的短键（kw/kg/tx/wy/mg）。
  String get key => switch (this) {
        LxPlatform.kuwo => 'kw',
        LxPlatform.kugou => 'kg',
        LxPlatform.qq => 'tx',
        LxPlatform.netease => 'wy',
        LxPlatform.migu => 'mg',
      };

  /// App 内 Song.platform 使用的平台名（与 ScriptSource 的平台映射一致）。
  String get songPlatform => switch (this) {
        LxPlatform.kuwo => 'kuwo',
        LxPlatform.kugou => 'kugou',
        LxPlatform.qq => 'qq',
        LxPlatform.netease => 'netease',
        LxPlatform.migu => 'migu',
      };

  String get label => switch (this) {
        LxPlatform.kuwo => '酷我',
        LxPlatform.kugou => '酷狗',
        LxPlatform.qq => 'QQ',
        LxPlatform.netease => '网易',
        LxPlatform.migu => '咪咕',
      };

  /// 目录能力由内置平台实现（酷狗走 App 自己的后端，不在此列）。
  bool get hasBuiltinCatalog => this != LxPlatform.kugou;
}
