import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pointycastle/export.dart' as pc;

import '../../data/models/song.dart';
import '../../sources/lx/lx_catalog.dart';
import '../../sources/lx/lx_platform.dart';

int _toInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v?.toString() ?? '') ?? 0;
}

/// 网易云账号信息（Cookie 登录后从 /api/nuser/account/get 解析）。
class NeteaseAccount {
  final int uid;
  final String nickname;
  final String? avatarUrl;
  final int vipType;

  /// 关注数（profile.follows）。
  final int follows;

  /// 粉丝数（profile.followeds）。
  final int followeds;

  /// 账号等级（profile.level）。
  final int level;

  /// 累计听歌数（profile.listenSongs）。
  final int listenSongs;

  const NeteaseAccount({
    required this.uid,
    required this.nickname,
    this.avatarUrl,
    this.vipType = 0,
    this.follows = 0,
    this.followeds = 0,
    this.level = 0,
    this.listenSongs = 0,
  });

  Map<String, dynamic> toJson() => {
        'uid': uid,
        'nickname': nickname,
        'avatarUrl': avatarUrl,
        'vipType': vipType,
        'follows': follows,
        'followeds': followeds,
        'level': level,
        'listenSongs': listenSongs,
      };

  factory NeteaseAccount.fromJson(Map<String, dynamic> json) => NeteaseAccount(
        uid: _toInt(json['uid']),
        nickname: (json['nickname'] ?? '').toString(),
        avatarUrl: json['avatarUrl']?.toString(),
        vipType: _toInt(json['vipType']),
        follows: _toInt(json['follows']),
        followeds: _toInt(json['followeds']),
        level: _toInt(json['level']),
        listenSongs: _toInt(json['listenSongs']),
      );
}

/// 网易云歌单（我的歌单页用）。
class NeteasePlaylist {
  final String id;
  final String name;
  final String? coverUrl;
  final int songCount;

  /// 歌单播放次数（接口缺省时为 0）。
  final int playCount;

  /// 是否为当前账号创建（否则为收藏）。
  final bool isCreated;

  /// 是否为「我喜欢的音乐」（specialType == 5，其 id 等于 uid）。
  final bool isLiked;

  const NeteasePlaylist({
    required this.id,
    required this.name,
    this.coverUrl,
    this.songCount = 0,
    this.playCount = 0,
    this.isCreated = false,
    this.isLiked = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'coverUrl': coverUrl,
        'songCount': songCount,
        'playCount': playCount,
        'isCreated': isCreated,
        'isLiked': isLiked,
      };

  factory NeteasePlaylist.fromJson(Map<String, dynamic> json) =>
      NeteasePlaylist(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        coverUrl: json['coverUrl']?.toString(),
        songCount: _toInt(json['songCount']),
        playCount: _toInt(json['playCount']),
        isCreated: json['isCreated'] == true,
        isLiked: json['isLiked'] == true,
      );
}

/// Cookie 登录失败时抛出，message 直接展示给用户。
class NeteaseAuthException implements Exception {
  final String message;
  const NeteaseAuthException(this.message);
  @override
  String toString() => message;
}

/// 网易云账号服务（换源模式，参考落雪：以 Cookie 方式登录）。
///
/// 与酷狗账号体系完全独立：酷狗走本地 Rust 后端，网易云这里直接以
/// Cookie 访问 `music.163.com/api/*` 的 legacy 接口（实测账号信息、歌单、
/// 每日推荐、喜欢列表均可通过 Cookie 获取，无需 weapi 加密）。
class NeteaseAccountService extends ChangeNotifier {
  NeteaseAccountService._();

  static final NeteaseAccountService instance = NeteaseAccountService._();

  static const _storage = FlutterSecureStorage();
  static const _kCookie = 'netease_cookie';
  static const _kAccount = 'netease_account';
  static const _kPlaylistsCache = 'netease_playlists_cache_v1';

  /// 歌单列表刷新节流间隔：间隔内重复进入直接复用缓存，不再请求。
  static const _playlistsRefreshInterval = Duration(minutes: 5);
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  String? _cookie;
  NeteaseAccount? _account;
  int _likedCount = 0;
  bool _initialized = false;
  Future<void>? _initFuture;

  /// 歌单列表内存缓存（配合磁盘缓存实现「秒开」）。
  List<NeteasePlaylist>? _playlistsMemCache;

  /// 上次成功拉取歌单列表的时间，用于刷新节流。
  DateTime? _lastPlaylistsFetchAt;

  String? get cookie => _cookie;
  NeteaseAccount? get account => _account;
  int get likedCount => _likedCount;
  bool get isLoggedIn => _cookie != null && _cookie!.trim().isNotEmpty;

  /// 启动时从安全存储恢复登录态（幂等）。
  Future<void> init() {
    if (_initialized) return _initFuture ?? Future.value();
    _initialized = true;
    _initFuture = _doInit();
    return _initFuture!;
  }

  Future<void> _doInit() async {
    try {
      final cookie = await _storage.read(key: _kCookie);
      final accJson = await _storage.read(key: _kAccount);
      if (cookie == null || cookie.trim().isEmpty) return;
      _cookie = cookie.trim();
      lxNeteaseCookie = _cookie;
      if (accJson != null && accJson.isNotEmpty) {
        try {
          _account = NeteaseAccount.fromJson(
            jsonDecode(accJson) as Map<String, dynamic>,
          );
        } catch (_) {}
      }
      lxNeteaseUid = _account?.uid;
      notifyListeners();
      // 后台刷新账号信息与红心数，失败不影响本地已展示的缓存。
      unawaited(_refreshAccount());
      unawaited(refreshLikedCount());
    } catch (e) {
      debugPrint('[NeteaseAccount] init failed: $e');
    }
  }

  /// Cookie 登录：校验并解析账号信息后持久化。
  Future<NeteaseAccount> loginWithCookie(String rawCookie) async {
    await init();
    final cookie = _normalizeCookieInput(rawCookie);
    if (cookie.isEmpty) {
      throw const NeteaseAuthException('请输入网易云 Cookie');
    }
    final account = await _fetchAccount(cookie);
    _cookie = cookie;
    _account = account;
    _playlistsMemCache = null; // 换账号：丢弃上个账号的列表缓存
    _lastPlaylistsFetchAt = null;
    lxNeteaseCookie = cookie;
    lxNeteaseUid = account.uid;
    await _storage.write(key: _kCookie, value: cookie);
    await _storage.write(key: _kAccount, value: jsonEncode(account.toJson()));
    notifyListeners();
    unawaited(refreshLikedCount());
    return account;
  }

  Future<void> logout() async {
    _cookie = null;
    _account = null;
    _likedCount = 0;
    _playlistsMemCache = null;
    _lastPlaylistsFetchAt = null;
    lxNeteaseCookie = null;
    lxNeteaseUid = null;
    lxNeteaseLikedPlaylistId = null;
    try {
      await _storage.delete(key: _kCookie);
      await _storage.delete(key: _kAccount);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _refreshAccount() async {
    final cookie = _cookie;
    if (cookie == null) return;
    try {
      final account = await _fetchAccount(cookie);
      _account = account;
      lxNeteaseUid = account.uid;
      await _storage.write(key: _kAccount, value: jsonEncode(account.toJson()));
      notifyListeners();
    } catch (e) {
      debugPrint('[NeteaseAccount] refresh failed: $e');
    }
  }

  Future<NeteaseAccount> _fetchAccount(String cookie) async {
    final res = await http
        .post(
          Uri.parse('https://music.163.com/api/nuser/account/get'),
          headers: _headers(cookie),
          body: '',
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final account = json['account'];
    final profile = json['profile'];
    final am = account is Map ? account : const {};
    final pm = profile is Map ? profile : const {};
    final uid = _toInt(pm['userId'] ?? am['id']);
    if (uid <= 0) {
      throw const NeteaseAuthException('Cookie 无效或已过期，请重新获取');
    }
    var nickname = _str(pm['nickname'] ?? am['nickname']).trim();
    var avatar = _neteaseImage(_str(pm['avatarUrl'] ?? am['avatarUrl']), size: 200);
    // 关注/粉丝/等级/听歌数：profile 里通常齐全，缺失时再走 user/detail 兜底。
    var follows = _toInt(pm['follows']);
    var followeds = _toInt(pm['followeds']);
    var level = _toInt(pm['level']);
    var listenSongs = _toInt(pm['listenSongs']);

    // account/get 有时只返回 account 而不带 profile，导致头像/昵称为空。
    // 另外 account/get 的 profile 往往不含「关注/粉丝/等级」：等级只由
    // user/detail 顶层返回，所以即便头像昵称齐全，level 仍会解析成 0 —— 不能
    // 只凭头像昵称判断，需一并兜底走 user/detail 把这几项补齐。
    if (avatar.isEmpty || nickname.isEmpty || pm.isEmpty || level == 0) {
      try {
        final detail = await _fetchProfile(uid, cookie);
        if (avatar.isEmpty) avatar = _neteaseImage(_str(detail['avatarUrl']), size: 200);
        if (nickname.isEmpty) nickname = _str(detail['nickname']).trim();
        if (follows == 0) follows = _toInt(detail['follows']);
        if (followeds == 0) followeds = _toInt(detail['followeds']);
        if (level == 0) level = _toInt(detail['level']);
        if (listenSongs == 0) listenSongs = _toInt(detail['listenSongs']);
      } catch (e) {
        debugPrint('[NeteaseAccount] profile fallback failed: $e');
      }
    }

    return NeteaseAccount(
      uid: uid,
      nickname: nickname.isEmpty ? '网易云用户' : nickname,
      avatarUrl: avatar.isEmpty ? null : avatar,
      vipType: _toInt(pm['vipType'] ?? am['vipType']),
      follows: follows,
      followeds: followeds,
      level: level,
      listenSongs: listenSongs,
    );
  }

  /// 兜底读取用户资料（/api/v1/user/detail/{uid}），返回 profile 字段。
  Future<Map<String, dynamic>> _fetchProfile(int uid, String cookie) async {
    final res = await http
        .get(
          Uri.parse('https://music.163.com/api/v1/user/detail/$uid'),
          headers: _headers(cookie),
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final profile = json['profile'];
    final out = profile is Map
        ? Map<String, dynamic>.from(profile)
        : <String, dynamic>{};
    // user/detail 的 level / listenSongs 位于**顶层**（不在 profile 内），
    // 合并进返回结果，供 _fetchAccount 统一读取。
    final topLevel = json['level'];
    if (out['level'] == null && topLevel != null) out['level'] = topLevel;
    final topListen = json['listenSongs'];
    if (out['listenSongs'] == null && topListen != null) {
      out['listenSongs'] = topListen;
    }
    return out;
  }

  /// 当前账号的全部歌单（含创建 + 收藏 + 我喜欢的音乐）。
  ///
  /// [force] 为 false 时做刷新节流：距上次成功拉取不足
  /// [_playlistsRefreshInterval] 就直接返回缓存，避免反复切页重复请求。
  Future<List<NeteasePlaylist>> getUserPlaylists({bool force = false}) async {
    final cookie = _cookie;
    final acc = _account;
    if (cookie == null || acc == null) return const [];

    if (!force) {
      final last = _lastPlaylistsFetchAt;
      if (last != null &&
          DateTime.now().difference(last) < _playlistsRefreshInterval) {
        final cached = _playlistsMemCache ?? await loadCachedPlaylists();
        if (cached.isNotEmpty) return cached;
      }
    }

    final uid = acc.uid;
    final res = await http
        .get(
          Uri.parse(
            'https://music.163.com/api/user/playlist?uid=$uid&limit=1000&offset=0',
          ),
          headers: _headers(cookie),
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final raw = json['playlist'];
    final out = <NeteasePlaylist>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final creator = e['creator'];
        final creatorId = creator is Map ? _toInt(creator['userId']) : 0;
        final id = _str(e['id']);
        final cover = _neteaseImage(_str(e['coverImgUrl']), size: 400);
        final isLiked = _toInt(e['specialType']) == 5 || id == '$uid';
        // 记录「我喜欢的音乐」真实歌单 id（specialType==5，通常不等于 uid）。
        if (isLiked) lxNeteaseLikedPlaylistId = id;
        out.add(NeteasePlaylist(
          id: id,
          name: _str(e['name']),
          coverUrl: cover.isEmpty ? null : cover,
          songCount: _toInt(e['trackCount']),
          playCount: _toInt(e['playCount']),
          isCreated: creatorId == uid,
          isLiked: isLiked,
        ));
      }
    }
    // 「我喜欢的音乐」置顶。
    out.sort((a, b) {
      if (a.isLiked == b.isLiked) return 0;
      return a.isLiked ? -1 : 1;
    });
    await _savePlaylistsCache(out);
    _lastPlaylistsFetchAt = DateTime.now();
    return out;
  }

  /// 读取上次成功拉取的歌单列表（磁盘 + 内存），用于进入即「秒开」，
  /// 随后再由 [getUserPlaylists] 后台刷新。按 uid 校验，换账号自动失效。
  Future<List<NeteasePlaylist>> loadCachedPlaylists() async {
    final acc = _account;
    if (acc == null) return const [];
    final mem = _playlistsMemCache;
    if (mem != null) return mem;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kPlaylistsCache);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      if (_toInt(decoded['uid']) != acc.uid) return const [];
      final listRaw = decoded['playlists'];
      if (listRaw is! List) return const [];
      final list = <NeteasePlaylist>[];
      for (final e in listRaw) {
        if (e is Map) {
          try {
            list.add(NeteasePlaylist.fromJson(Map<String, dynamic>.from(e)));
          } catch (_) {}
        }
      }
      _playlistsMemCache = list;
      return list;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _savePlaylistsCache(List<NeteasePlaylist> list) async {
    final acc = _account;
    if (acc == null) return;
    _playlistsMemCache = list;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kPlaylistsCache,
        jsonEncode({
          'uid': acc.uid,
          'playlists': list.map((e) => e.toJson()).toList(),
        }),
      );
    } catch (_) {}
  }

  /// 我喜欢的音乐（id == uid 的歌单）中的所有歌曲。
  Future<List<Song>> getLikedSongs() async {
    final acc = _account;
    if (!isLoggedIn || acc == null) return const [];
    if (lxCatalogFor(LxPlatform.netease) == null) return const [];
    return fetchNeteaseLikedSongs(acc.uid);
  }

  Future<void> refreshLikedCount() async {
    if (!isLoggedIn || _account == null) {
      if (_likedCount != 0) {
        _likedCount = 0;
        notifyListeners();
      }
      return;
    }
    try {
      final songs = await getLikedSongs();
      _likedCount = songs.length;
      notifyListeners();
    } catch (e) {
      debugPrint('[NeteaseAccount] liked count failed: $e');
    }
  }

  /// 每日推荐歌曲（/api/v1/discovery/recommend/songs，需登录 Cookie）。
  Future<List<Song>> getDailyRecommend() async {
    final cookie = _cookie;
    if (cookie == null) return const [];
    final res = await http
        .get(
          Uri.parse('https://music.163.com/api/v1/discovery/recommend/songs'),
          headers: _headers(cookie),
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final dynamic data = json['recommend'] ??
        (json['data'] is Map ? (json['data'] as Map)['dailySongs'] : null);
    final songs = parseNeteaseSongs(data);
    // 每日推荐为 legacy 接口，部分返回不带封面，用 song/detail 补齐。
    return enrichNeteaseCovers(songs);
  }

  /// 将歌曲收藏到指定网易云歌单（需登录 Cookie）。
  ///
  /// 走 legacy `api/playlist/manipulate/tracks`，body 形如
  /// `op=add&pid=<歌单id>&trackIds=[<歌曲id>]&imme=true`。
  /// 成功后网易云返回 `code == 200`（部分场景 `status == 1/200`）。
  Future<void> addSongToPlaylist(int playlistId, int trackId) async {
    final cookie = _cookie;
    if (cookie == null || cookie.trim().isEmpty) {
      throw const NeteaseAuthException('请先登录网易云');
    }
    final res = await http
        .post(
          Uri.parse('https://music.163.com/api/playlist/manipulate/tracks'),
          headers: {
            ..._headers(cookie),
            'Content-Type': 'application/x-www-form-urlencoded',
          },
          body: 'op=add&pid=$playlistId&trackIds=[$trackId]&imme=true',
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final code = _toInt(json['code']);
    final status = _toInt(json['status']);
    if (code == 200 || code == 201 || status == 1 || status == 200) {
      return;
    }
    final msg = _str(json['message'] ?? json['msg']).trim();
    throw NeteaseAuthException(msg.isEmpty ? '收藏失败（code=$code）' : msg);
  }

  /// 将歌曲从指定网易云歌单移除（取消收藏，需登录 Cookie）。
  ///
  /// 与 [addSongToPlaylist] 同接口，仅 body 的 `op` 换为 `del`。
  Future<void> removeSongFromPlaylist(int playlistId, int trackId) async {
    final cookie = _cookie;
    if (cookie == null || cookie.trim().isEmpty) {
      throw const NeteaseAuthException('请先登录网易云');
    }
    final res = await http
        .post(
          Uri.parse('https://music.163.com/api/playlist/manipulate/tracks'),
          headers: {
            ..._headers(cookie),
            'Content-Type': 'application/x-www-form-urlencoded',
          },
          body: 'op=del&pid=$playlistId&trackIds=[$trackId]&imme=true',
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final code = _toInt(json['code']);
    final status = _toInt(json['status']);
    if (code == 200 || code == 201 || status == 1 || status == 200) {
      return;
    }
    final msg = _str(json['message'] ?? json['msg']).trim();
    throw NeteaseAuthException(msg.isEmpty ? '取消收藏失败（code=$code）' : msg);
  }

  /// 红心 / 取消红心（需登录 Cookie）。
  ///
  /// 「我喜欢的音乐」是网易云隐私歌单（id == uid），不能用
  /// `playlist/manipulate/tracks`（pid=uid 会被判「歌单不存在」）。
  /// 关键：legacy `/api/song/like`（表单 trackId）虽返回 `code=200`，但**不落库**
  /// （真机验证：返回 200 后 like/get 查不到该曲）。真正生效的是 weapi 接口
  /// `/weapi/song/like`，其 params 需 AES-128-CBC 双层加密、encSecKey 需 RSA。
  Future<void> likeSong(int trackId, bool like) async {
    final cookie = _cookie;
    if (cookie == null || cookie.trim().isEmpty) {
      throw const NeteaseAuthException('请先登录网易云');
    }
    final csrf = _csrfFromCookie(cookie);
    final enc = _weapi({
      'alg': 'itembased',
      'trackId': trackId,
      'like': like.toString(),
      'time': '3',
      'csrf_token': csrf,
    });
    final res = await http
        .post(
          Uri.parse('https://music.163.com/weapi/song/like'),
          headers: {
            'User-Agent': _ua,
            'Referer': 'https://music.163.com/',
            'Cookie': _withDefaults(cookie),
            'Content-Type': 'application/x-www-form-urlencoded',
          },
          body: {
            'params': enc.params,
            'encSecKey': enc.encSecKey,
          },
        )
        .timeout(const Duration(seconds: 12));
    final json = _decode(res);
    final code = _toInt(json['code']);
    if (code == 200) return;
    final msg = _str(json['message'] ?? json['msg']).trim();
    throw NeteaseAuthException(
      msg.isNotEmpty ? msg : '${like ? '收藏' : '取消收藏'}失败（code=$code）',
    );
  }

  // ==================== 内部工具 ====================
  Map<String, String> _headers(String cookie) => {
        'User-Agent': _ua,
        'Referer': 'https://music.163.com/',
        'Cookie': _withDefaults(cookie),
      };

  static String _withDefaults(String cookie) {
    final c = cookie.trim();
    if (c.isEmpty) return 'os=pc; appver=2.0.2';
    final lower = c.toLowerCase();
    final parts = <String>[c];
    if (!lower.contains('os=')) parts.add('os=pc');
    if (!lower.contains('appver=')) parts.add('appver=2.0.2');
    return parts.join('; ');
  }

  // ==================== 网易云 weapi 加密 ====================
  // 写接口（红心/收藏）必须走 weapi：params 为 AES-128-CBC 双层加密、
  // encSecKey 为 RSA 公钥模幂。算法与官方 NeteaseCloudMusicApi 逐字一致。
  static const String _weapiPresetKey = '0CoJUm6Qyw8W8jud';
  static const String _weapiIv = '0102030405060708';
  static const String _weapiModulus =
      '00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';
  static const String _weapiPubKey = '010001';
  static const String _weapiBase62 =
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

  String _weapiSecretKey() {
    final rnd = Random.secure();
    final sb = StringBuffer();
    for (var i = 0; i < 16; i++) {
      sb.write(_weapiBase62[rnd.nextInt(_weapiBase62.length)]);
    }
    return sb.toString();
  }

  String _aesEncryptWeapi(String text, String secKey) {
    final cipher = pc.PaddedBlockCipherImpl(
      pc.PKCS7Padding(),
      pc.CBCBlockCipher(pc.AESEngine()),
    );
    cipher.init(
      true,
      pc.PaddedBlockCipherParameters<pc.CipherParameters, pc.CipherParameters>(
        pc.ParametersWithIV<pc.CipherParameters>(
          pc.KeyParameter(Uint8List.fromList(utf8.encode(secKey))),
          Uint8List.fromList(utf8.encode(_weapiIv)),
        ),
        null,
      ),
    );
    final out = cipher.process(Uint8List.fromList(utf8.encode(text)));
    return base64.encode(out);
  }

  String _rsaEncryptWeapi(String secretKey) {
    // 反转 secretKey 的字节，转 hex，再 RSA 公钥模幂，左补零到 256 hex。
    final bytes = utf8.encode(secretKey).reversed.toList();
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final base = BigInt.parse(hex, radix: 16);
    final exp = BigInt.parse(_weapiPubKey, radix: 16);
    final mod = BigInt.parse(_weapiModulus, radix: 16);
    return base.modPow(exp, mod).toRadixString(16).padLeft(256, '0');
  }

  ({String params, String encSecKey}) _weapi(Map<String, dynamic> obj) {
    final text = jsonEncode(obj);
    final secretKey = _weapiSecretKey();
    final params =
        _aesEncryptWeapi(_aesEncryptWeapi(text, _weapiPresetKey), secretKey);
    final encSecKey = _rsaEncryptWeapi(secretKey);
    return (params: params, encSecKey: encSecKey);
  }

  static String _csrfFromCookie(String cookie) {
    final m = RegExp(r'__csrf=([^;]+)').firstMatch(cookie);
    return m?.group(1)?.trim() ?? '';
  }

  static String _normalizeCookieInput(String raw) {
    var c = raw.trim();
    if (c.toLowerCase().startsWith('cookie:')) {
      c = c.substring(7).trim();
    }
    c = c.replaceAll(RegExp(r'[\r\n]+'), '; ').trim();
    // 用户可能只粘贴了 MUSIC_U 的值，缺少键名时补全。
    if (c.isNotEmpty && !c.contains('=')) {
      c = 'MUSIC_U=$c';
    }
    return c;
  }

  static Map<String, dynamic> _decode(http.Response res) {
    final text = utf8.decode(res.bodyBytes, allowMalformed: true).trim();
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw const NeteaseAuthException('网易云响应异常，请稍后重试');
    }
    final decoded = jsonDecode(text.substring(start, end + 1));
    if (decoded is Map<String, dynamic>) return decoded;
    return <String, dynamic>{};
  }

  static String _https(String url) {
    final u = url.trim();
    if (u.isEmpty) return '';
    // 协议相对地址（//host/...）补齐 https，否则图片无法解析。
    if (u.startsWith('//')) return 'https:$u';
    if (u.startsWith('http://')) return u.replaceFirst('http://', 'https://');
    return u;
  }

  /// 网易云图片地址：统一走 HTTPS 并附加 `?param=WxH` 返回合适尺寸。
  ///
  /// CDN 原图可达数 MB，头像/歌单封面只需小图；已带 `param=` 的保持原样。
  static String _neteaseImage(String url, {int size = 400}) {
    final u = _https(url);
    if (u.isEmpty) return '';
    if (u.contains('param=')) return u;
    final sep = u.contains('?') ? '&' : '?';
    return '$u${sep}param=${size}y$size';
  }

  static String _str(dynamic v) => v == null ? '' : v.toString();
}
