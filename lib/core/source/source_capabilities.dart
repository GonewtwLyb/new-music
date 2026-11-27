/// 音源能力位。
///
/// UI / tab / 设置项一律通过能力协商显隐，不直接判断“是不是酷狗”。
enum Cap {
  search,
  songUrl,
  lyric,
  cover,
  rankList,
  featured,
  dailyPublic,
  playlistDetail,

  // ===== 酷狗专属 =====
  account,
  login,
  vipQuality,
  cloudDisk,
  personalFm,
  listenTogether,
  comment,
  mv,
  artist,
  album,
  audiobook,
}

extension CapLabel on Cap {
  String get label => switch (this) {
        Cap.search => '搜索',
        Cap.songUrl => '取播放链接',
        Cap.lyric => '歌词',
        Cap.cover => '封面',
        Cap.rankList => '排行榜',
        Cap.featured => '精选歌单',
        Cap.dailyPublic => '每日推荐',
        Cap.playlistDetail => '歌单详情',
        Cap.account => '账号',
        Cap.login => '登录',
        Cap.vipQuality => 'VIP 音质',
        Cap.cloudDisk => '云盘',
        Cap.personalFm => '私人 FM',
        Cap.listenTogether => '一起听',
        Cap.comment => '评论',
        Cap.mv => 'MV',
        Cap.artist => '歌手',
        Cap.album => '专辑',
        Cap.audiobook => '听书',
      };
}

/// 一个 tab 对音源能力的要求。
///
/// [allOf] 必须全部具备；[anyOf] 至少具备一个；两者同时存在时同时满足。
class TabSourceRule {
  final Set<Cap> allOf;
  final Set<Cap> anyOf;

  const TabSourceRule({
    this.allOf = const <Cap>{},
    this.anyOf = const <Cap>{},
  });

  bool allows(Set<Cap> caps) {
    if (!allOf.every(caps.contains)) return false;
    if (anyOf.isNotEmpty && !anyOf.any(caps.contains)) return false;
    return true;
  }
}

/// tab id → 音源能力要求。
///
/// 平台过滤仍由 `kAllAvailableTabs` 负责；这里是第二层“来源过滤”。
/// 第三层“用户隐藏”仍由 TabConfigProvider 的 hiddenTabs 负责。
const Map<String, TabSourceRule> kTabSourceRules = {
  'discover': TabSourceRule(anyOf: {Cap.search, Cap.dailyPublic, Cap.featured}),
  'favorites': TabSourceRule(),
  'launchpad': TabSourceRule(),
  'library': TabSourceRule(),
  'user': TabSourceRule(),
  'fm': TabSourceRule(allOf: {Cap.personalFm}),
  'coverflow': TabSourceRule(),
  'search': TabSourceRule(allOf: {Cap.search}),
  'charts': TabSourceRule(allOf: {Cap.rankList}),
  // 换源模式专属歌单入口：目录由内置平台提供，不额外要求脚本能力。
  'playlists': TabSourceRule(),
  'ip': TabSourceRule(anyOf: {Cap.featured, Cap.dailyPublic}),
  'recognition': TabSourceRule(),
  'audiobook': TabSourceRule(allOf: {Cap.audiobook}),
  'scene': TabSourceRule(anyOf: {Cap.featured, Cap.dailyPublic}),
  'channel': TabSourceRule(anyOf: {Cap.featured}),
  'sheet': TabSourceRule(),
  'brush': TabSourceRule(anyOf: {Cap.dailyPublic, Cap.featured}),
  'listen_together': TabSourceRule(allOf: {Cap.listenTogether}),
  'settings': TabSourceRule(),
};

bool tabSupportsCaps(String tabId, Set<Cap> caps) {
  return (kTabSourceRules[tabId] ?? const TabSourceRule()).allows(caps);
}
