import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../core/source/song_identity.dart';
import '../../data/models/song.dart';
import 'lx_platform.dart';

/// 一条平台榜单。
class LxBoard {
  final String id;
  final String name;
  final String? coverUrl;
  final int songCount;

  const LxBoard({
    required this.id,
    required this.name,
    this.coverUrl,
    this.songCount = 0,
  });
}

/// 一条平台歌单（推荐 / 搜索 / 广场）。
class LxPlaylist {
  final String id;
  final String name;
  final String? coverUrl;
  final int songCount;
  final String? creator;

  const LxPlaylist({
    required this.id,
    required this.name,
    this.coverUrl,
    this.songCount = 0,
    this.creator,
  });
}

/// 榜单 / 歌单 id 需要带上平台，才能在详情页被路由回对应平台模块。
String encodeLxBoardId(LxPlatform platform, String rawId) =>
    'lxboard:${platform.name}:$rawId';

String encodeLxPlaylistId(LxPlatform platform, String rawId) =>
    'lxpl:${platform.name}:$rawId';

({LxPlatform platform, String rawId})? parseLxRef(String id, String prefix) {
  final parts = id.split(':');
  if (parts.length < 3 || parts[0] != prefix) return null;
  LxPlatform? platform;
  for (final p in LxPlatform.values) {
    if (p.name == parts[1]) {
      platform = p;
      break;
    }
  }
  if (platform == null) return null;
  return (platform: platform, rawId: parts.sublist(2).join(':'));
}

/// 换源模式下网易云登录 Cookie（含 MUSIC_U 等）。
///
/// 未登录为 null。由 `NeteaseAccountService` 在登录 / 登出 / 启动恢复时写入，
/// 供网易云目录请求（歌单详情、喜欢列表等）携带账号态；为空时保持匿名访问。
String? lxNeteaseCookie;

/// 当前登录网易云账号的 uid（未登录为 null）。
///
/// 「我喜欢的音乐」歌单原始 id 就等于 uid，但 v6 歌单详情对这类隐私歌单
/// 既不返回 trackIds 也不内联 tracks；据此可在详情页加载时识别出喜欢歌单，
/// 回退 `/api/song/like/get` 取全量喜欢歌曲。由 `NeteaseAccountService`
/// 在登录 / 登出 / 启动恢复时写入。
int? lxNeteaseUid;

/// 当前账号「我喜欢的音乐」歌单的真实 id（注意：通常不等于 uid）。
///
/// 网易云特殊歌单（specialType==5）的 id 一般是独立分配的（如 4987378632），
/// 只有服务端恰好把它设为 uid 时才相等。由 `NeteaseAccountService` 拉取歌单
/// 列表后写入，供 `v6/playlist/detail` 精确拉取该歌单的真实 trackIds 顺序。
String? lxNeteaseLikedPlaylistId;

/// 网易云歌单播放次数缓存（playlistId → playCount）。
///
/// [LxCatalog.playlistSongs] 已请求 v6 详情，这里顺手把 playCount 记下来，
/// 详情页取播放次数时直接命中，不再重复请求同一接口。
final Map<String, int> _neteasePlayCountCache = <String, int>{};

/// 落雪内置平台目录接口。
///
/// 只负责「目录」：搜索、排行榜、歌单；取链/歌词/封面仍由自定义脚本完成。
abstract class LxCatalog {
  const LxCatalog();

  LxPlatform get platform;

  Future<List<Song>> search(String keyword, {int page = 1, int limit = 30});

  Future<List<LxBoard>> boards();

  Future<List<Song>> boardSongs(String boardId, {int page = 1, int limit = 60});

  Future<List<LxPlaylist>> featuredPlaylists({int page = 1});

  Future<List<LxPlaylist>> searchPlaylists(String keyword, {int page = 1});

  Future<List<Song>> playlistSongs(String playlistId,
      {int page = 1, int limit = 100});

  /// 平台歌单播放次数（取不到返回 0，详情页据此决定是否展示）。
  ///
  /// 默认平台不提供，支持的平台（如网易云）按需覆写。
  Future<int> playlistPlayCount(String playlistId) async => 0;

  /// 平台原生歌词（LRC 文本）。换源模式下脚本只负责播放链接，
  /// 歌词由平台模块直接提供；无接口或失败时返回 null。
  Future<String?> lyric(String rawId);
}

LxCatalog? lxCatalogFor(LxPlatform platform) => switch (platform) {
      LxPlatform.kuwo => const _KuwoCatalog(),
      LxPlatform.qq => const _QQCatalog(),
      LxPlatform.netease => const _NeteaseCatalog(),
      LxPlatform.migu => const _MiguCatalog(),
      LxPlatform.kugou => null,
    };

// ==================== 公共工具 ====================

const _ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

Future<dynamic> _getJson(
  String url, {
  Map<String, String>? headers,
}) async {
  final res = await http
      .get(Uri.parse(url), headers: {
        'User-Agent': _ua,
        'Accept': 'application/json, text/plain, */*',
        ...?headers,
      })
      .timeout(const Duration(seconds: 10));
  final text = utf8.decode(res.bodyBytes, allowMalformed: true).trim();
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start < 0 || end <= start) {
    throw FormatException('响应不是 JSON（HTTP ${res.statusCode}）');
  }
  return jsonDecode(text.substring(start, end + 1));
}

Map<String, dynamic> _map(dynamic v) =>
    v is Map<String, dynamic> ? v : const <String, dynamic>{};

List<dynamic> _list(dynamic v) => v is List ? v : const <dynamic>[];

String _str(dynamic v) => v == null ? '' : v.toString();

int _int(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(_str(v)) ?? 0;
}

String? _abs(String? url, {String prefix = ''}) {
  if (url == null) return null;
  final u = url.trim();
  if (u.isEmpty) return null;
  if (u.startsWith('http://') || u.startsWith('https://')) return u;
  final path = u.startsWith('/') ? u.substring(1) : u;
  return '$prefix$path';
}

Song _song(
  LxPlatform platform, {
  required String rawId,
  required String title,
  required String artist,
  String album = '',
  int seconds = 0,
  String? coverUrl,
  String? albumId,
  String? artistId,
}) {
  final id = rawId.trim();
  return Song(
    id: SongIdentity.encodeScriptId(platform.songPlatform, id),
    title: title.trim().isEmpty ? '未知歌曲' : title.trim(),
    artist: artist.trim().isEmpty ? '未知歌手' : artist.trim(),
    album: album.trim(),
    duration: Duration(seconds: seconds > 0 ? seconds : 0),
    artworkUri: _abs(coverUrl),
    isOnline: true,
    platform: platform.songPlatform,
    source: 'script',
    sourceId: id,
    albumId: albumId,
    artistId: artistId,
  );
}

String _joinArtists(dynamic singers) {
  final names = _list(singers)
      .map((e) => e is Map ? _str(e['name']) : _str(e))
      .where((e) => e.isNotEmpty)
      .toList();
  return names.join('、');
}

/// 毫秒 → LRC 时间标签 `[mm:ss.cc]`。
String _lrcTime(int milliseconds) {
  final total = milliseconds < 0 ? 0 : milliseconds;
  final mm = (total ~/ 60000).toString().padLeft(2, '0');
  final ss = ((total % 60000) ~/ 1000).toString().padLeft(2, '0');
  final cc = ((total % 1000) ~/ 10).toString().padLeft(2, '0');
  return '[$mm:$ss.$cc]';
}

// ==================== 酷我 ====================

class _KuwoCatalog extends LxCatalog {
  const _KuwoCatalog();

  @override
  LxPlatform get platform => LxPlatform.kuwo;

  static const List<LxBoard> _boards = [
    LxBoard(id: '93', name: '飙升榜'),
    LxBoard(id: '16', name: '热歌榜'),
    LxBoard(id: '145', name: '会员榜'),
    LxBoard(id: '158', name: '抖音热歌榜'),
    LxBoard(id: '187', name: '趋势榜'),
    LxBoard(id: '26', name: '怀旧榜'),
    LxBoard(id: '104', name: '华语榜'),
    LxBoard(id: '182', name: '粤语榜'),
    LxBoard(id: '22', name: '欧美榜'),
    LxBoard(id: '184', name: '韩语榜'),
    LxBoard(id: '183', name: '日语榜'),
  ];

  String _cover(String? pic) =>
      _abs(pic, prefix: 'https://img1.kuwo.cn/star/albumcover/') ?? '';

  @override
  Future<List<Song>> search(String keyword,
      {int page = 1, int limit = 30}) async {
    final url = 'https://search.kuwo.cn/r.s?client=kt'
        '&all=${Uri.encodeComponent(keyword)}'
        '&pn=${page - 1}&rn=$limit&uid=0'
        '&ver=kwplayer_ar_9.2.2.1&vipver=1&show_copyright_off=1'
        '&newver=1&ft=music&cluster=0&strategy=2012&encoding=utf8'
        '&rformat=json&vermerge=1&mobi=1';
    final json = await _getJson(url);
    return _list(json['abslist']).map((e) {
      final item = _map(e);
      final rid = _str(item['MUSICRID']).replaceFirst('MUSIC_', '');
      return _song(
        platform,
        rawId: rid,
        title: _str(item['SONGNAME']),
        artist: _str(item['ARTIST']),
        album: _str(item['ALBUM']),
        seconds: _int(item['DURATION']),
        coverUrl: _cover(_str(item['web_albumpic_short'])),
        albumId: _str(item['ALBUMID']),
        artistId: _str(item['ARTISTID']),
      );
    }).toList();
  }

  @override
  Future<List<LxBoard>> boards() async => _boards;

  @override
  Future<List<Song>> boardSongs(String boardId,
      {int page = 1, int limit = 60}) async {
    final url = 'https://kbangserver.kuwo.cn/ksong.s?from=pc&fmt=json'
        '&pn=${page - 1}&rn=$limit&type=bang&data=content&id=$boardId'
        '&show_copyright_off=0&pcmp4=1&isbang=1';
    final json = await _getJson(url);
    return _list(json['musiclist']).map((e) {
      final item = _map(e);
      return _song(
        platform,
        rawId: _str(item['id']),
        title: _str(item['name']),
        artist: _str(item['artist']),
        album: _str(item['album']),
        seconds: _int(item['duration']),
        coverUrl: _cover(_str(item['pic'])),
        albumId: _str(item['albumid']),
        artistId: _str(item['artistid']),
      );
    }).toList();
  }

  @override
  Future<List<LxPlaylist>> featuredPlaylists({int page = 1}) async {
    final url = 'https://wapi.kuwo.cn/api/pc/classify/playlist/getRcmPlayList'
        '?loginUid=0&loginSid=0&appUid=76039576&pn=$page&rn=30&order=hot';
    final json = await _getJson(url);
    final data = _list(_map(json['data'])['data']);
    return data.map((e) {
      final item = _map(e);
      return LxPlaylist(
        id: _str(item['id']),
        name: _str(item['name']),
        coverUrl: _cover(_str(item['img'])),
        songCount: _int(item['total']),
        creator: _str(item['uname']),
      );
    }).toList();
  }

  @override
  Future<List<LxPlaylist>> searchPlaylists(String keyword,
      {int page = 1}) async {
    final url = 'https://search.kuwo.cn/r.s'
        '?all=${Uri.encodeComponent(keyword)}'
        '&fn=search&rn=30&pn=${page - 1}&vipver=MUSIC_8.7.7.0_BCS37'
        '&devid=28156413&ft=playlist&plat=pc&needliveshow=0'
        '&encoding=utf8&rformat=json&ver=mbox';
    try {
      final json = await _getJson(url);
      final items = _list(json['abslist'])
          .map((e) => _map(e))
          .where((e) => _str(e['id']).isNotEmpty)
          .toList();
      if (items.isEmpty) return featuredPlaylists(page: page);
      return items.map((item) {
        return LxPlaylist(
          id: _str(item['id']),
          name: _str(item['name']),
          coverUrl: _cover(_str(item['pic'])),
          songCount: _int(item['songnum'] ?? item['total']),
          creator: _str(item['uname']),
        );
      }).toList();
    } catch (_) {
      return featuredPlaylists(page: page);
    }
  }

  @override
  Future<List<Song>> playlistSongs(String playlistId,
      {int page = 1, int limit = 100}) async {
    final url = 'https://nplserver.kuwo.cn/pl.svc?op=getlistinfo'
        '&pid=$playlistId&pn=${page - 1}&rn=$limit&encode=utf8'
        '&keyset=pl2012&identity=kuwo&pcmp4=1'
        '&vipver=MUSIC_9.0.5.0_W1&newver=1';
    final json = await _getJson(url);
    return _list(json['musiclist']).map((e) {
      final item = _map(e);
      return _song(
        platform,
        rawId: _str(item['id']),
        title: _str(item['name']),
        artist: _str(item['artist']),
        album: _str(item['album']),
        seconds: _int(item['duration']),
        coverUrl: _cover(_str(item['albumpic'])),
        albumId: _str(item['albumid']),
        artistId: _str(item['artistid']),
      );
    }).toList();
  }

  @override
  Future<String?> lyric(String rawId) async {
    final json = await _getJson(
      'https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=$rawId&eq=1&lrc=1',
    );
    final list = _list(_map(json['data'])['lrclist']);
    if (list.isEmpty) return null;
    final buffer = StringBuffer();
    for (final e in list) {
      final item = _map(e);
      final seconds = double.tryParse(_str(item['time'])) ?? 0;
      buffer.writeln(
          '${_lrcTime((seconds * 1000).round())}${_str(item['lineLyric'])}');
    }
    final text = buffer.toString().trim();
    return text.isEmpty ? null : text;
  }
}

// ==================== QQ 音乐 ====================

class _QQCatalog extends LxCatalog {
  const _QQCatalog();

  @override
  LxPlatform get platform => LxPlatform.qq;

  static const Map<String, String> _headers = {
    'Referer': 'https://y.qq.com/',
  };

  static String? _cover(String albumMid) => albumMid.isEmpty
      ? null
      : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg';

  Song _fromSong(Map<String, dynamic> item) {
    final albumMid = _str(item['albummid']);
    return _song(
      platform,
      rawId: _str(item['songmid']),
      title: _str(item['songname'] ?? item['name']),
      artist: _joinArtists(item['singer']),
      album: _str(item['albumname']),
      seconds: _int(item['interval']),
      coverUrl: _cover(albumMid),
      albumId: albumMid,
      artistId: _list(item['singer'])
          .map((e) => _map(e)['mid'] ?? _map(e)['id'])
          .map(_str)
          .firstWhere((e) => e.isNotEmpty, orElse: () => ''),
    );
  }

  @override
  Future<List<Song>> search(String keyword,
      {int page = 1, int limit = 30}) async {
    final url = 'https://c.y.qq.com/soso/fcgi-bin/client_search_cp'
        '?p=$page&n=$limit&w=${Uri.encodeComponent(keyword)}'
        '&format=json&cr=1&t=0&aggr=1&lossless=0&flag_qc=0'
        '&remoteplace=txt.yqq.song';
    final json = await _getJson(url, headers: _headers);
    final data = _map(json['data']);
    final song = _map(data['song']);
    return _list(song['list']).map((e) => _fromSong(_map(e))).toList();
  }

  @override
  Future<List<LxBoard>> boards() async {
    final json = await _getJson(
      'https://c.y.qq.com/v8/fcg-bin/fcg_myqq_toplist.fcg'
      '?format=json&g_tk=5381&uin=0&needNewCode=1&platform=h5',
      headers: _headers,
    );
    return _list(_map(json['data'])['topList']).map((e) {
      final item = _map(e);
      return LxBoard(
        id: _str(item['id']),
        name: _str(item['topTitle']),
        coverUrl: _abs(_str(item['picUrl'])),
        songCount: _int(item['listenCount']),
      );
    }).toList();
  }

  @override
  Future<List<Song>> boardSongs(String boardId,
      {int page = 1, int limit = 60}) async {
    final begin = (page - 1) * limit;
    final json = await _getJson(
      'https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg'
      '?topid=$boardId&format=json&page=detail&tpl=3&type=top'
      '&song_begin=$begin&song_num=$limit',
      headers: _headers,
    );
    return _list(json['songlist']).map((e) {
      final item = _map(e);
      return _fromSong(_map(item['data']).isEmpty ? item : _map(item['data']));
    }).toList();
  }

  @override
  Future<List<LxPlaylist>> featuredPlaylists({int page = 1}) async {
    final json = await _getJson(
      'https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg'
      '?categoryId=10000000&sortId=5&sin=${(page - 1) * 30}'
      '&ein=${page * 30 - 1}&format=json&inCharset=utf8&outCharset=utf-8'
      '&platform=yqq&needNewCode=0',
      headers: _headers,
    );
    return _list(_map(json['data'])['list']).map((e) {
      final item = _map(e);
      final pic = _str(item['imgurl']).replaceFirst('http://', 'https://');
      return LxPlaylist(
        id: _str(item['dissid']),
        name: _str(item['dissname']),
        coverUrl: pic.isEmpty ? null : pic,
        songCount: _int(item['listennum']),
        creator: _str(item['introduction']),
      );
    }).toList();
  }

  @override
  Future<List<LxPlaylist>> searchPlaylists(String keyword,
          {int page = 1}) async =>
      // QQ 的歌单搜索接口已失效，退回歌单广场，保证换源模式下歌单可用。
      featuredPlaylists(page: page);

  @override
  Future<List<Song>> playlistSongs(String playlistId,
      {int page = 1, int limit = 100}) async {
    final json = await _getJson(
      'https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg'
      '?type=1&json=1&utf8=1&onlysong=0&disstid=$playlistId&format=json',
      headers: _headers,
    );
    final cd = _list(json['cdlist']).map(_map).toList();
    if (cd.isEmpty) return const [];
    return _list(cd.first['songlist']).map((e) => _fromSong(_map(e))).toList();
  }

  @override
  Future<String?> lyric(String rawId) async {
    final json = await _getJson(
      'https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg'
      '?songmid=$rawId&format=json&nobase64=1&g_tk=5381',
      headers: _headers,
    );
    final raw = _str(json['lyric']);
    if (raw.isEmpty) return null;
    if (raw.contains('[')) return raw;
    try {
      final decoded = utf8.decode(base64Decode(raw), allowMalformed: true);
      return decoded.trim().isEmpty ? null : decoded;
    } catch (_) {
      return null;
    }
  }
}

// ==================== 网易云音乐 ====================

class _NeteaseCatalog extends LxCatalog {
  const _NeteaseCatalog();

  @override
  LxPlatform get platform => LxPlatform.netease;

  static Map<String, String> get _headers {
    final cookie = lxNeteaseCookie;
    final base = (cookie == null || cookie.trim().isEmpty)
        ? 'appver=2.0.2; os=pc'
        : '${cookie.trim()}; appver=2.0.2; os=pc';
    return {
      'Referer': 'https://music.163.com/',
      'Cookie': base,
    };
  }

  Song _fromSong(Map<String, dynamic> item) => _neteaseSongFromJson(item);

  @override
  Future<List<Song>> search(String keyword,
      {int page = 1, int limit = 30}) async {
    final offset = (page - 1) * limit;
    final json = await _getJson(
      'https://music.163.com/api/search/get'
      '?s=${Uri.encodeComponent(keyword)}&type=1&limit=$limit&offset=$offset',
      headers: _headers,
    );
    final songs = _list(_map(json['result'])['songs'])
        .map((e) => _fromSong(_map(e)))
        .toList();
    // /api/search/get 的 album 仅返回 picId、不含 picUrl，导致搜索结果无封面，
    // 这里用 song/detail 批量补齐封面。
    return _withCovers(songs);
  }

  @override
  Future<List<LxBoard>> boards() async {
    final json = await _getJson(
      'https://music.163.com/api/toplist',
      headers: _headers,
    );
    return _list(json['list']).map((e) {
      final item = _map(e);
      return LxBoard(
        id: _str(item['id']),
        name: _str(item['name']),
        coverUrl: _abs(_str(item['coverImgUrl'])),
      );
    }).toList();
  }

  @override
  Future<List<Song>> boardSongs(String boardId,
          {int page = 1, int limit = 100}) =>
      playlistSongs(boardId, page: page, limit: limit);

  @override
  Future<List<LxPlaylist>> featuredPlaylists({int page = 1}) async {
    final offset = (page - 1) * 30;
    final json = await _getJson(
      'https://music.163.com/api/playlist/list'
      '?cat=${Uri.encodeComponent('全部')}&order=hot&limit=30'
      '&offset=$offset&total=true',
      headers: _headers,
    );
    return _list(json['playlists']).map((e) {
      final item = _map(e);
      return LxPlaylist(
        id: _str(item['id']),
        name: _str(item['name']),
        coverUrl: _abs(_str(item['coverImgUrl'])),
        songCount: _int(item['trackCount']),
        creator: _str(_map(item['creator'])['nickname']),
      );
    }).toList();
  }

  @override
  Future<List<LxPlaylist>> searchPlaylists(String keyword,
      {int page = 1}) async {
    final offset = (page - 1) * 30;
    final json = await _getJson(
      'https://music.163.com/api/search/get'
      '?s=${Uri.encodeComponent(keyword)}&type=1000&limit=30&offset=$offset',
      headers: _headers,
    );
    return _list(_map(json['result'])['playlists']).map((e) {
      final item = _map(e);
      return LxPlaylist(
        id: _str(item['id']),
        name: _str(item['name']),
        coverUrl: _abs(_str(item['coverImgUrl'])),
        songCount: _int(item['trackCount']),
        creator: _str(_map(item['creator'])['nickname']),
      );
    }).toList();
  }

  @override
  Future<List<Song>> playlistSongs(String playlistId,
      {int page = 1, int limit = 100}) async {
    // 注意：legacy 接口 /api/playlist/detail 已废弃（匿名与登录均返回
    // {"code":20001}，tracks 为空），会导致「我喜欢的音乐」等歌单无数据。
    // 改用 v6 接口：其 trackIds 是完整的歌曲 id 列表（tracks 仅内联前若干首），
    // 再按 id 批量补全歌曲详情，保证歌单 / 榜单 / 喜欢列表都能完整加载。
    final json = await _getJson(
      'https://music.163.com/api/v6/playlist/detail?id=$playlistId',
      headers: _headers,
    );
    final playlist = _map(json['playlist'] ?? json['result']);
    // 顺手缓存播放次数，供详情页展示（不额外请求接口）。
    _neteasePlayCountCache[playlistId] = _int(playlist['playCount']);
    // v6 的 trackIds 即歌单的官方展示顺序：普通歌单是用户排定的顺序，
    // 「我喜欢的音乐」（specialType==5）则是收藏时间倒序（最新收藏在最上）。
    // 因此直接沿用 trackIds 顺序批量补全详情即可，绝不能按 at 重排或反转，
    // 否则会与官方顺序相反（这正是之前排序对不上的根因）。
    final ids = <String>[];
    for (final e in _list(playlist['trackIds'])) {
      final id = _str(_map(e)['id']);
      if (id.isEmpty) continue;
      ids.add(id);
    }
    if (ids.isEmpty) {
      // 个别歌单不返回 trackIds 时，回退使用内联 tracks。
      final inline = _list(playlist['tracks'])
          .map((e) => _fromSong(_map(e)))
          .toList();
      if (inline.isNotEmpty) return inline;
      // 「我喜欢的音乐」等隐私歌单：v6 详情既不返回 trackIds 也不内联 tracks。
      // 仅当目标就是当前登录用户（id == uid）时，回退 like/get 取全量喜欢歌曲。
      final uid = lxNeteaseUid;
      if (uid != null && uid.toString() == playlistId) {
        return _likedSongsFallback(uid);
      }
      return const [];
    }
    return _songsByIds(ids);
  }

  @override
  Future<int> playlistPlayCount(String playlistId) async {
    final cached = _neteasePlayCountCache[playlistId];
    if (cached != null) return cached;
    // 未命中缓存（如歌曲来自本地缓存、本次未走 playlistSongs）时补一次详情。
    try {
      final json = await _getJson(
        'https://music.163.com/api/v6/playlist/detail?id=$playlistId',
        headers: _headers,
      );
      final playlist = _map(json['playlist'] ?? json['result']);
      final count = _int(playlist['playCount']);
      _neteasePlayCountCache[playlistId] = count;
      return count;
    } catch (_) {
      return 0;
    }
  }

  /// like/get 兜底：隐私喜欢歌单的 v6 详情为空时，取全量喜欢歌曲 id 再批量补全。
  Future<List<Song>> _likedSongsFallback(int uid) async {
    final json = await _getJson(
      'https://music.163.com/api/song/like/get?uid=$uid',
      headers: _headers,
    );
    // ids 项可能是纯 id 字符串，也可能是含 id/at 的 Map（部分版本带收藏时间）。
    final ids = <String>[];
    final likedAt = <String, int>{};
    for (final e in _list(json['ids'] ?? _map(json['data'])['ids'])) {
      final m = e is Map ? e : null;
      final id = _str(m != null ? m['id'] : e);
      if (id.isEmpty) continue;
      ids.add(id);
      final at = m != null ? _int(m['at']) : 0;
      if (at > 0) likedAt[id] = at;
    }
    if (ids.isEmpty) {
      // 少数版本直接内联 songs。
      return _list(json['songs']).map((e) => _fromSong(_map(e))).toList();
    }
    // 「我喜欢的音乐」官方按收藏时间倒序展示（最新收藏在最上）。
    // 若接口带 at 时间戳则直接按 at 降序；否则 like/get 返回的 ids 为
    // 「最早→最晚」收藏顺序，需反转成倒序才能与官方一致。
    final List<String> orderedIds;
    if (likedAt.isNotEmpty) {
      final sorted = List<String>.from(ids);
      sorted.sort((a, b) => (likedAt[b] ?? 0).compareTo(likedAt[a] ?? 0));
      orderedIds = sorted;
    } else {
      orderedIds = ids.reversed.toList();
    }
    return _songsByIds(orderedIds);
  }

  /// 按歌曲 id 批量拉取网易云歌曲详情（/api/song/detail，单次上限约 500 首）。
  /// v6 歌单接口只内联少量 tracks，需要用它把完整的 trackIds 补全为歌曲。
  Future<List<Song>> _songsByIds(List<String> ids) async {
    // /api/song/detail 单次请求超过约 200 首会被截断（实测 229 首只回 201 首），
    // 导致「我喜欢的音乐」等大歌单丢歌且数量对不上。这里必须小批量请求。
    const batchSize = 100;
    final raw = <Song>[];
    for (var i = 0; i < ids.length; i += batchSize) {
      final end = (i + batchSize) < ids.length ? i + batchSize : ids.length;
      final slice = ids.sublist(i, end);
      final json = await _getJson(
        'https://music.163.com/api/song/detail'
        '?ids=${Uri.encodeComponent('[${slice.join(',')}]')}',
        headers: _headers,
      );
      raw.addAll(_list(json['songs']).map((e) => _fromSong(_map(e))));
    }
    // /api/song/detail 不保证返回顺序与入参 ids 一致，会导致歌单/「我喜欢的音乐」
    // 的歌曲顺序与网易云官方对不上。这里按请求 ids 顺序还原；缺失（下架/删除）
    // 的歌曲直接跳过，保证其余歌曲顺序仍与官方一致且不丢歌。
    if (raw.length <= 1) return raw;
    final byId = <String, Song>{};
    for (final song in raw) {
      final key = song.sourceId ?? '';
      if (key.isEmpty) continue;
      byId[key] = song;
    }
    final ordered = <Song>[];
    for (final id in ids) {
      final song = byId[id];
      if (song != null) ordered.add(song);
    }
    // 若入参 id 与返回歌曲 id 形态不一致（无法匹配），退回接口原序。
    return ordered.isEmpty ? raw : ordered;
  }

  /// 补齐歌曲封面：部分 legacy 接口（搜索、每日推荐）返回的歌曲对象不带
  /// album.picUrl，用 song/detail 批量回填，避免列表 / 播放页无封面。
  Future<List<Song>> _withCovers(List<Song> songs) async {
    final needsCover = songs.any((s) =>
        (s.artworkUri == null || s.artworkUri!.isEmpty) &&
        (s.sourceId != null && s.sourceId!.isNotEmpty));
    if (!needsCover) return songs;
    final ids = songs
        .map((s) => s.sourceId ?? '')
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return songs;
    try {
      final full = await _songsByIds(ids);
      final covers = <String, String?>{
        for (final s in full) s.sourceId ?? '': s.artworkUri,
      };
      return songs.map((s) {
        final hasCover = s.artworkUri != null && s.artworkUri!.isNotEmpty;
        if (hasCover) return s;
        final cover = covers[s.sourceId];
        return cover == null ? s : s.copyWith(artworkUri: cover);
      }).toList();
    } catch (_) {
      return songs;
    }
  }

  @override
  Future<String?> lyric(String rawId) async {
    final json = await _getJson(
      'https://music.163.com/api/song/lyric?id=$rawId&lv=1&kv=1&tv=-1',
      headers: _headers,
    );
    final text = _str(_map(json['lrc'])['lyric']);
    return text.trim().isEmpty ? null : text;
  }
}

/// 网易云封面统一走 HTTPS，并附加 `?param=WxH` 请求 CDN 返回合适尺寸。
///
/// CDN 上的原图可达 1500×1500、约 3.9MB/张，直接拉原图会让列表/播放页封面
/// 长时间空白；`?param=500y500` 约 0.5MB，肉眼几乎无差别，显著加快首显。
String? _neteaseCover(String? url, {int size = 500}) {
  final abs = _abs(url);
  if (abs == null) return null;
  var u = abs.startsWith('http://')
      ? 'https://${abs.substring('http://'.length)}'
      : abs;
  // 已带尺寸参数则保持原样，避免重复 param。
  if (u.contains('param=')) return u;
  final sep = u.contains('?') ? '&' : '?';
  return '$u${sep}param=${size}y$size';
}

/// 解析网易云歌曲 JSON，兼容 legacy `artists/album/duration` 与
/// weapi `ar/al/dt` 两种字段形态，供目录与账号服务复用。
Song _neteaseSongFromJson(Map<String, dynamic> item) {
  final album = _map(item['album'] ?? item['al']);
  final artists = _list(item['artists'] ?? item['ar']);
  return _song(
    LxPlatform.netease,
    rawId: _str(item['id']),
    title: _str(item['name']),
    artist: _joinArtists(artists),
    album: _str(album['name'] ?? item['albumName']),
    seconds: _int(item['duration'] ?? item['dt']) ~/ 1000,
    coverUrl: _neteaseCover(_str(album['picUrl'] ?? album['blurPicUrl'] ?? '')),
    albumId: _str(album['id']),
    artistId: artists.isEmpty ? '' : _str(_map(artists.first)['id']),
  );
}

/// 供账号服务（每日推荐、喜欢列表等）批量解析网易云歌曲。
List<Song> parseNeteaseSongs(dynamic rawList) =>
    _list(rawList).map((e) => _neteaseSongFromJson(_map(e))).toList();

/// 补齐网易云歌曲封面（供搜索、每日推荐等 legacy 接口不返回封面的场景复用）。
Future<List<Song>> enrichNeteaseCovers(List<Song> songs) =>
    const _NeteaseCatalog()._withCovers(songs);

/// 拉取「我喜欢的音乐」全量歌曲（其歌单 id 等于用户 uid）。
///
/// 优先走 v6 歌单详情（trackIds + 批量详情）；若拿不到任何歌曲
/// （如隐私歌单不返回 trackIds），回退 `/api/song/like/get` 取全部
/// 喜欢歌曲 id 后再批量补全详情。
Future<List<Song>> fetchNeteaseLikedSongs(int uid) async {
  const catalog = _NeteaseCatalog();
  // 优先使用「我喜欢的音乐」真实歌单 id（specialType==5，通常不等于 uid），
  // 这样 v6 详情才能返回完整 trackIds 及其官方顺序（最新收藏在最上）。
  // 尚未获知真实 id 时再退回 uid。
  final likedId = lxNeteaseLikedPlaylistId?.trim() ?? '';
  final pid = likedId.isNotEmpty ? likedId : '$uid';
  final songs = await catalog.playlistSongs(pid);
  if (songs.isNotEmpty) return songs;
  return catalog._likedSongsFallback(uid);
}

// ==================== 咪咕音乐 ====================

class _MiguCatalog extends LxCatalog {
  const _MiguCatalog();

  @override
  LxPlatform get platform => LxPlatform.migu;

  static const Map<String, String> _headers = {
    'channel': '014000DIA2',
    'Referer': 'https://app.c.nf.migu.cn/',
  };

  static String? _cover(String? img) =>
      _abs(img, prefix: 'https://d.musicapp.migu.cn');

  Song _fromSearch(Map<String, dynamic> item) {
    final albums = _list(item['albums']);
    final albumName = albums.isEmpty
        ? _str(item['txt3'] ?? item['album'])
        : _str(_map(albums.first)['name']);
    final images = _list(item['imgItems']);
    final cover = images.isEmpty
        ? _str(item['img3'] ?? item['img'])
        : _str(_map(images.first)['img']);
    final singers = _list(item['singers']);
    return _song(
      platform,
      rawId: _str(item['copyrightId'] ?? item['id']),
      title: _str(item['name'] ?? item['songName'] ?? item['txt']),
      artist: singers.isEmpty ? _str(item['txt2']) : _joinArtists(singers),
      album: albumName,
      seconds: _int(item['duration']),
      coverUrl: _cover(cover),
      albumId: albums.isEmpty ? '' : _str(_map(albums.first)['id']),
      artistId: singers.isEmpty ? '' : _str(_map(singers.first)['id']),
    );
  }

  /// 榜单 / 广场里的歌曲结构（resType==2）。
  Song _fromContent(Map<String, dynamic> item) {
    return _song(
      platform,
      rawId: _str(item['copyrightId'] ?? item['resId']),
      title: _str(item['txt'] ?? item['name']),
      artist: _str(item['txt2']),
      album: _str(item['txt3']),
      coverUrl: _cover(_str(item['img'])),
      albumId: _str(item['albumId']),
      artistId: _str(item['singerId']),
    );
  }

  @override
  Future<List<Song>> search(String keyword,
      {int page = 1, int limit = 30}) async {
    const switchJson =
        '{"song":1,"album":0,"singer":0,"tag":0,"mv":0,"playlist":0}';
    final url = 'https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/search_all.do'
        '?isCorrect=0&isCopyright=1&pageNo=$page&pageSize=$limit'
        '&searchSwitch=${Uri.encodeComponent(switchJson)}&sort=1'
        '&text=${Uri.encodeComponent(keyword)}';
    final json = await _getJson(url, headers: _headers);
    final result = _map(json['songResultData'])['result'];
    return _list(result).map((e) => _fromSearch(_map(e))).toList();
  }

  @override
  Future<List<LxBoard>> boards() async {
    final json = await _getJson(
      'https://app.c.nf.migu.cn/pc/bmw/rank/rank-index/v1.0',
      headers: _headers,
    );
    final out = <LxBoard>[];
    final seen = <String>{};
    for (final group in _list(_map(json['data'])['contents'])) {
      for (final e in _list(_map(group)['contents'])) {
        final item = _map(e);
        final id = _str(item['rankId']);
        if (id.isEmpty || !seen.add(id)) continue;
        out.add(LxBoard(
          id: id,
          name: _str(item['rankName']),
          coverUrl: _cover(_str(item['imageUrl'])),
        ));
      }
    }
    return out;
  }

  @override
  Future<List<Song>> boardSongs(String boardId,
      {int page = 1, int limit = 100}) async {
    final json = await _getJson(
      'https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/querycontentbyId.do'
      '?columnId=$boardId&needAll=0',
      headers: _headers,
    );
    final contents = _list(_map(json['columnInfo'])['contents']);
    return contents
        .map(_map)
        .where((e) => _str(e['resType']) == '2')
        .map(_fromContent)
        .toList();
  }

  List<LxPlaylist> _playlistsFrom(dynamic contents) {
    final out = <LxPlaylist>[];
    final seen = <String>{};
    for (final e in _list(contents)) {
      final item = _map(e);
      final resType = _str(item['resType']);
      final id = _str(item['resId']);
      if (id.isEmpty || !seen.add(id)) continue;
      // 2021 = 歌单；其它类型（榜单、歌手、MV）不要。
      if (resType.isNotEmpty && resType != '2021') continue;
      if (resType.isEmpty && !_str(item['action']).contains('song-list-info')) {
        continue;
      }
      out.add(LxPlaylist(
        id: id,
        name: _str(item['txt']),
        coverUrl: _cover(_str(item['img'])),
      ));
    }
    return out;
  }

  @override
  Future<List<LxPlaylist>> featuredPlaylists({int page = 1}) async {
    final json = await _getJson(
      'https://app.c.nf.migu.cn/pc/bmw/page-data/playlist-square-recommend/v1.0'
      '?templateVersion=2&pageNo=$page',
      headers: _headers,
    );
    final data = _map(json['data']);
    final out = <LxPlaylist>[];
    final seen = <String>{};
    for (final block in _list(data['contents'])) {
      for (final pl in _playlistsFrom(_map(block)['contents'])) {
        if (seen.add(pl.id)) out.add(pl);
      }
    }
    return out;
  }

  @override
  Future<List<LxPlaylist>> searchPlaylists(String keyword,
          {int page = 1}) =>
      featuredPlaylists(page: page);

  @override
  Future<List<Song>> playlistSongs(String playlistId,
      {int page = 1, int limit = 100}) async {
    final json = await _getJson(
      'https://app.c.nf.migu.cn/MIGUM3.0/resource/playlist/song/v2.0'
      '?pageNo=$page&pageSize=$limit&playlistId=$playlistId',
      headers: _headers,
    );
    return _list(_map(json['data'])['songList']).map((e) {
      final item = _map(e);
      final singers = _list(item['singerList']);
      return _song(
        platform,
        rawId: _str(item['copyrightId'] ?? item['songId']),
        title: _str(item['songName']),
        artist: singers.isEmpty ? '' : _joinArtists(singers),
        album: _str(item['album']),
        seconds: _int(item['duration']),
        coverUrl: _cover(_str(item['img3'] ?? item['img1'])),
        albumId: _str(item['albumId']),
        artistId: singers.isEmpty ? '' : _str(_map(singers.first)['id']),
      );
    }).toList();
  }

  @override
  Future<String?> lyric(String rawId) async {
    final json = await _getJson(
      'https://music.migu.cn/v3/api/music/audioPlayer/getLyric'
      '?copyrightId=$rawId',
      headers: _headers,
    );
    final text = _str(_map(json['data'])['lyric']);
    return text.trim().isEmpty ? null : text;
  }
}

// ==================== 原生歌词 ====================

/// 按歌曲 id（`script::<platform>::<rawId>`）取平台原生歌词。
///
/// 换源模式下自定义脚本只负责播放链接，歌词由内置平台模块提供；
/// 非 LX 歌曲、酷狗平台或取词失败时返回 null，交由上层回落。
Future<String?> lxLyricForSong(String songId) async {
  final identity = SongIdentity.tryParse(songId);
  if (identity == null) return null;
  final LxPlatform? platform = switch (identity.platform) {
    'kuwo' => LxPlatform.kuwo,
    'qq' => LxPlatform.qq,
    'netease' => LxPlatform.netease,
    'migu' => LxPlatform.migu,
    _ => null,
  };
  if (platform == null) return null;
  final catalog = lxCatalogFor(platform);
  if (catalog == null) return null;
  try {
    final lyric = await catalog.lyric(identity.rawId);
    if (lyric == null || lyric.trim().isEmpty) return null;
    return lyric;
  } catch (_) {
    return null;
  }
}
