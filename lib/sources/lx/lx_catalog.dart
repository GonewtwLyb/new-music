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

  static const Map<String, String> _headers = {
    'Referer': 'https://music.163.com/',
    'Cookie': 'appver=2.0.2; os=pc',
  };

  Song _fromSong(Map<String, dynamic> item) {
    final album = _map(item['album']);
    final artists = _list(item['artists'] ?? item['ar']);
    return _song(
      platform,
      rawId: _str(item['id']),
      title: _str(item['name']),
      artist: _joinArtists(artists),
      album: _str(album['name'] ?? item['albumName']),
      seconds: _int(item['duration'] ?? item['dt']) ~/ 1000,
      coverUrl: _abs(_str(album['picUrl'] ?? '')),
      albumId: _str(album['id']),
      artistId: artists.isEmpty
          ? ''
          : _str(_map(artists.first)['id']),
    );
  }

  @override
  Future<List<Song>> search(String keyword,
      {int page = 1, int limit = 30}) async {
    final offset = (page - 1) * limit;
    final json = await _getJson(
      'https://music.163.com/api/search/get'
      '?s=${Uri.encodeComponent(keyword)}&type=1&limit=$limit&offset=$offset',
      headers: _headers,
    );
    return _list(_map(json['result'])['songs'])
        .map((e) => _fromSong(_map(e)))
        .toList();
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
    final json = await _getJson(
      'https://music.163.com/api/playlist/detail?id=$playlistId',
      headers: _headers,
    );
    return _list(_map(json['result'])['tracks'])
        .map((e) => _fromSong(_map(e)))
        .toList();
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
