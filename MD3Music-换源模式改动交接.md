# MD3Music 换源模式改动交接

> 适用对象：接手后续修复 / 开发的 Agent  
> 重要：后续已有其他 Agent 处理过构建和启动闪退。接手前先执行 `git status` / `git diff`，以当前工作区代码为准；本文描述的是这轮换源模式改造的主体内容，不保证与后续补丁逐行一致。

---

## 1. 项目与技术栈

- 项目：`md3Music-rust-local-force/`
- Flutter：3.50 stable 附近（`pubspec.yaml` SDK 约束 `^3.12.0`）
- Android：AGP 9.1.1、Gradle 9.3.1、Kotlin 2.3.20、compileSdk 36、NDK 28.2.13676358、CMake 3.22.1
- 播放：fork 版 `just_audio` → ExoPlayer
- 原音乐源：酷狗 Rust 动态库 `libkugou_server.so`，Dart 通过 `dart:ffi` 启动本地 HTTP 服务，再由 `KugouApiClient` 请求
- 新增换源：QuickJS（`flutter_js`）执行用户导入的 JS 音源脚本
- 持久化：SharedPreferences / SecureStorage / sqflite
- 构建：GitHub Actions，已有 `ci.yml`、`main.yml`、`debug-build.yml`，另加 `build-source-mode-apk.yml`

---

## 2. 目标与硬约束

目标：在不破坏酷狗模式的前提下，增加「酷狗模式 / 换源模式」双后端，换源模式实现 P0 + P1。

硬约束：

1. 上层只依赖 `MusicSource`，通过 `SourceManager` 拿当前实现，不直连 `KugouApiClient` 或 JS 引擎。
2. `Cap` 能力枚举驱动 UI / tab / 设置项显隐，不写散落的 `if (模式)`。
3. `SourceMode{kugou|script}` 是唯一全局开关，持久化；切模式 = 换 `MusicSource` 实现对象。
4. 先包 `KugouSource` 纯转发（零行为变化），再叠 `ScriptSource`；随时可切回酷狗。
5. 换源模式 Rust 服务可不启动；QuickJS 引擎延迟到首次使用。
6. 脚本 URL 不暴露给酷狗模块；回退开关默认开。

---

## 3. 架构分层

```text
UI（搜索/播放器/榜单/歌单/我的/音源设置）
        ↓
KugouProvider（复用现有 UI 的桥） / PlayerProvider（取链咽喉点）
        ↓
SourceManager（唯一入口，模式、能力、健康、回退、收藏）
        ↓
MusicSource
  ├── KugouSource → KugouApiClient → Rust 本地服务 → 酷狗上游
  └── ScriptSource → JsEngine(QuickJS) → 用户 JS 脚本
```

`SourceManager` 是单例 `ChangeNotifier`；`SourceModeProvider` 只是 UI 投影，唯一真相仍在 `SourceManager`。

---

## 4. 新增文件

### 4.1 `lib/core/source/`

- `music_source.dart`
  - `MusicSource` 抽象
  - `ResolvedUrl{url, actual, actualCode, isTrial, fromFallback, headers}`
  - `PlaylistRef{kind, id, rankCid, page}`
  - `PlaylistCard`、`Rank`、`SourceHealth/status`、`SourceException`
- `source_capabilities.dart`
  - `Cap`：search / songUrl / lyric / cover / rankList / featured / dailyPublic / playlistDetail
  - 酷狗专属：account / login / vipQuality / cloudDisk / personalFm / listenTogether / comment / mv / artist / album / audiobook
  - `TabSourceRule`、`kTabSourceRules`、`tabSupportsCaps`
- `quality_map.dart`
  - `AudioQuality` 从 `player_provider.dart` 迁移至此
  - 映射：standard↔128、high↔320、flac↔flac、hires↔flac24bit
  - `qualityDisplayLabel`（真实档显示）、`clampQuality`、`availableAudioQualities`
- `song_identity.dart`
  - `SongIdentity`、`SongSourceX` 扩展
  - 脚本复合 id：`script::<scriptId>::<base64Url(rawId)>`
- `source_manager.dart`
  - 单例、模式、能力、当前源、URL 解析、回退、健康流
  - 本地收藏按 `platform` 分键
  - `getScriptLyric` 给 KugouProvider 的歌词桥
- `source_mode.dart`
  - `SourceMode{kugou, script}`
- `source_mode_provider.dart`
  - UI 侧模式/回退开关投影

### 4.2 `lib/sources/kugou/`

- `kugou_source.dart`
  - 酷狗薄封装，仅转发 `KugouApiClient`
  - `getSongUrl` 保持原 `getSongUrlWithFallback` 行为
  - `matchSong`：脚本歌曲按歌名 + 歌手 + 专辑 + 时长打分，供回落使用

### 4.3 `lib/sources/script/`

- `script_source.dart`
  - 脚本实现：search / getSongUrl / getLyric / getCover / getRankList / getFeaturedPlaylists / getDailyRecommend / getPlaylist
  - 兼容 `source` 对象或全局函数；方法别名 `musicUrl` / `lyric` / `pic` / `getRank` / `getRecommend` / `getFeatured`
  - 健康状态流
- `script_models.dart`
  - `ScriptManifest`（id/name/author/version/description/capabilities/qualities/enabled/时间）
  - 元数据解析：`@name`、`@author`、`@version`、`@capabilities`、`@qualities`
  - `ScriptTestResult`
- `script_repository.dart`
  - 脚本正文落 app support 目录 `source_scripts/`
  - 索引落 SharedPreferences `settings_script_index_v1`
  - 导入、文件选择、删除、启用、读取
- `script_url_proxy.dart`
  - DLNA 用的局域网本地代理
  - 绑定 `0.0.0.0`，选 wlan/ap/eth 的局域网 IP
  - 30 分钟 token；每次拉流重新向脚本要新地址；转发 Range/UA/Referer
- `engine/js_engine.dart`
  - QuickJS 懒启动
  - `onMessage('md3')` 异步桥
  - `invoke` 用 `evaluateAsync` 等 Promise
  - `probe` 探测脚本函数
- `engine/user_api.dart`
  - Dart 侧 HTTP、showMessage、md5/base64 兜底
- `engine/preload_script.dart`
  - 注入 `userApi`：httpFetch/request、cryptoMd5/AES/RSA、base64、buffer、onShowMessage
  - 兼容 `lx` 对象
  - 同步 crypto 在 JS 内实现；HTTP/提示走 `sendMessage`

### 4.4 UI

- `lib/modules/source_manager/source_settings_page.dart`
  - 模式切换、脚本导入/启用/测试/删除、能力总览、健康 banner、回退开关
- `lib/modules/user/script_user_center_page.dart`
  - 换源模式「我的」页：隐藏 VIP/签到/云盘，保留设置/历史/音源管理/本地收藏入口

### 4.5 构建与文档

- `third_party/flutter_js/`
  - vendored QuickJS 插件
  - 已改 `compileSdk 36`、`namespace`、JDK 17
  - `pubspec.yaml` 移除 Android 插件平台，避免 `GeneratedPluginRegistrant` 注册缺失类
- `.github/workflows/build-source-mode-apk.yml`
  - 手动打 lite arm64 单包
  - 校验 APK 必须含 `libfastdev_quickjs_runtime.so`
  - 校验 `classes.dex` 不能含 `io.abner.flutter_js.FlutterJsPlugin`
- `SOURCE_MODE_BUILD_NOTES.md`
- `GITHUB_BUILD.md`
- `HANDOFF_PROMPT.md`

---

## 5. 修改的现有文件

- `lib/data/models/song.dart`
  - 新增 `platform`、`source`、`sourceId`
  - `fromJson` / `toJson` / `copyWith` 同步
- `lib/data/repositories/settings_repository.dart`
  - `getSourceMode/setSourceMode`
  - `getActiveScriptId/setActiveScriptId`
  - `getScriptFallbackToKugou/setScriptFallbackToKugou`
  - tab 配置按模式读写：`settings_tab_order_script`、`settings_hidden_tabs_script`
  - “还原设置”保护脚本索引与当前脚本 id
- `lib/providers/player_provider.dart`
  - `AudioQuality` 迁移并继续 export
  - 取链咽喉点改走 `SourceManager.resolveSongUrl`
  - 脚本歌曲跳过酷狗登录/Rust 启动
  - 脚本歌曲强制重新取链，避免过期直链
  - 脚本封面失败不影响播放
  - 预取、恢复、交叉淡化、云盘兜底等取链路径统一适配
- `lib/providers/kugou_provider.dart`
  - 脚本模式搜索、歌词、排行榜、歌单、每日推荐桥接
  - 映射回原 `KugouSongDetail` / `KugouRank` / `KugouPlaylistBrief`，复用现有页面
- `lib/providers/tab_config_provider.dart`
  - 平台 ∩ 来源能力 ∩ 用户隐藏三层过滤
  - 每模式独立布局记忆
  - 监听 `SourceManager` 模式/能力变化
- `lib/providers/dlna_provider.dart`
  - 脚本歌曲走 `ScriptUrlProxy` 本地中转
- `lib/modules/user/user_center_page.dart`
  - 换源模式直接返回 `ScriptUserCenterPage`
  - AppBar 增加音源设置入口
- `lib/app.dart`
  - 注册 `SourceManager` / `SourceModeProvider`
- `lib/main.dart`
  - 换源模式启动期不启动 Rust
- `pubspec.yaml`
  - `flutter_js` 改为 `path: third_party/flutter_js`
- `android/app/build.gradle.kts`
  - 加 `fastdev-jsruntimes-quickjs:0.3.6` AAR
- `android/app/proguard-rules.pro`
  - 加 `com.fastdev.**` keep

---

## 6. 功能完成度

### P0 已完成

- 模式切换持久化
- QuickJS 引擎封装 + user-api 桥接（HTTP / crypto / base64）
- 音源管理页：导入 / 启用 / 测试 / 删除 / 能力总览
- 搜索 → 结果 → 播放闭环（复用现有搜索页和播放器）
- LRC 歌词复用现有渲染器
- 本地缓存 / 历史复用现有模块
- `KugouSource` 薄封装
- `PlayerProvider` 取链咽喉点走 `SourceManager`

### P1 已完成

- 音质映射 + 真实档显示（`flac24bit` 显示 24bit 无损）
- 本地收藏按 platform 分键（`source_favorites_<platform>`）
- 歌单详情 / 排行榜 / 每日推荐通过 `KugouProvider` 桥接现有页面
- DLNA 脚本直链本地代理中转
- 取链失败自动回落酷狗（可配，默认开）
- 源健康 banner
- tab 三层过滤 + 每模式独立布局
- 「我的」页按模式换卡片（换源模式隐藏 VIP/签到/云盘）

### 已知未完整

- 脚本收藏列表页目前是入口占位，只完成了按 platform 分键的数据层
- 脚本模式 HTTP 直链在 ExoPlayer 下受 Android network security config 限制；HTTPS 正常，DLNA 代理不受此限制
- 没有在本机完成 `flutter analyze` / `flutter build`；构建验证依赖 GitHub Actions / PC
- 后续已有其他 Agent 修过构建/闪退，当前代码可能与本清单有差异

---

## 7. 关键数据契约

- 脚本歌曲 `Song.id = script::<scriptId>::<base64Url(rawId)>`
- 其他字段：
  - `platform`：`kugou` 或脚本源 id
  - `source`：`kugou` / `script`
  - `sourceId`：平台内原始 hash/songmid
- 旧数据 `platform/source/sourceId` 为 null，通过 id 前缀或默认 `kugou` 推断
- `SongIdentity.fromSong` 同时兼容新旧 Song
- `songInfo` 传给脚本：`{name, singer, albumName, duration, source, hash}`
- 脚本音质：`128` / `320` / `flac` / `flac24bit`

SharedPreferences key：

```text
settings_source_mode
settings_script_source_id
settings_script_fallback_kugou
settings_script_index_v1
settings_tab_order_script
settings_hidden_tabs_script
source_favorites_<platform>
```

---

## 8. 构建说明

本地：

```bash
flutter clean
rm -rf .dart_tool
flutter pub get
flutter build apk --release \
  --flavor lite \
  --split-per-abi \
  --target-platform android-arm64 \
  --android-project-arg=md3EnableImpeller=false
```

产物：

```text
build/app/outputs/flutter-apk/app-arm64-v8a-lite-release.apk
```

GitHub Actions：

- 最简：`Actions` → `Build Source Mode APK` → `Run workflow`
- 完整：`CI Build`，打 4 个包并自动建 `ci-<sha>` Release

---

## 9. 启动闪退历史根因（已处理）

旧 APK：

- `GeneratedPluginRegistrant` 仍注册 `io.abner.flutter_js.FlutterJsPlugin`
- `classes.dex` 中没有该类
- 启动时抛 `NoClassDefFoundError`，`catch (Exception)` 接不住 `Error`，进程退出

修复方向：

- `third_party/flutter_js/pubspec.yaml` 移除 Android 插件平台声明
- `android/app/build.gradle.kts` 直接依赖 `fastdev-jsruntimes-quickjs:0.3.6` AAR，保留 `libfastdev_quickjs_runtime.so`
- `proguard-rules.pro` 保留 `com.fastdev.**`
- workflow 校验 APK 的 `classes.dex` 不含 `FlutterJsPlugin`

---

## 10. 接手回归清单

1. 酷狗模式：登录、云盘、私人 FM、一起听、评论、蝰蛇母带、歌词、榜单
2. 换源模式：导入脚本 → 启用 → 测试 → 搜索 → 播放 → 歌词 → 封面
3. 换源模式：排行榜、歌单详情、每日推荐
4. 音质：128/320/flac/flac24bit 请求与真实档显示
5. 切模式：tab 布局是否各自记忆、能力过滤是否正确
6. 取链失败：回退开关开/关两条路径
7. DLNA：脚本歌曲投屏，局域网设备能否拉到流
8. 「我的」页：换源模式卡片与酷狗模式卡片切换
9. 冷启动：换源模式不启动 Rust；切回酷狗后按需启动
10. 构建产物：`libfastdev_quickjs_runtime.so` 存在、`classes.dex` 不含 `FlutterJsPlugin`

---

## 11. 排查命令

```bash
# APK 原生库
unzip -l app.apk | grep -E 'libfastdev_quickjs_runtime|libapp.so|classes.*dex'

# 插件注册残留
unzip -p app.apk classes.dex | strings | grep -E 'io.abner.flutter_js.FlutterJsPlugin|flutter_js'

# 设备日志
adb uninstall com.md3music.md3music
adb install -r app.apk
adb logcat -c
# 手动打开 App，闪退后：
adb logcat -b crash -d
adb logcat -d | grep -i -E 'md3music|flutter|FATAL|AndroidRuntime|NoClassDefFoundError|UnsatisfiedLinkError'
```

---

## 12. 给接手 Agent 的一句话

先看 `git status` / `git diff` 确认当前代码，再判定是 Gradle 构建、APK 校验、安装签名还是启动闪退；不要为了修崩溃删掉换源功能，酷狗模式必须保持原行为。
