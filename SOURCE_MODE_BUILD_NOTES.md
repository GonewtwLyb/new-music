# 换源模式落地说明 / 构建备注

## 已落盘

新增：

- `lib/core/source/`：`music_source`、`source_capabilities`、`source_manager`、`song_identity`、`quality_map`、`source_mode`、`source_mode_provider`
- `lib/sources/kugou/kugou_source.dart`
- `lib/sources/script/`：`script_source`、`script_models`、`script_repository`、`script_url_proxy`、`engine/`
- `lib/modules/source_manager/source_settings_page.dart`
- `lib/modules/user/script_user_center_page.dart`
- `third_party/flutter_js/`：vendored QuickJS 插件，已适配 AGP 9 / compileSdk 36 / namespace
- `.github/workflows/build-source-mode-apk.yml`：GitHub Actions 手动打单包
- `GITHUB_BUILD.md`：GitHub 上传与构建步骤

修改：

- `lib/data/models/song.dart`（platform / source / sourceId）
- `lib/data/repositories/settings_repository.dart`（sourceMode、脚本 id、回退开关、按模式 tab 键）
- `lib/providers/tab_config_provider.dart`（平台 ∩ 来源 ∩ 用户三层过滤、每模式独立布局）
- `lib/providers/player_provider.dart`（AudioQuality 迁移、取链咽喉点走 SourceManager、脚本强制刷新 URL）
- `lib/providers/kugou_provider.dart`（搜索/歌词/榜单/歌单/每日推荐脚本桥）
- `lib/providers/dlna_provider.dart`（脚本直链走本地中转）
- `lib/modules/user/user_center_page.dart`（换源模式「我的」页 + 音源入口）
- `lib/app.dart`（注册 SourceManager / SourceModeProvider）
- `lib/main.dart`（换源模式启动期不拉起 Rust）
- `pubspec.yaml`（`flutter_js` 改为 `path: third_party/flutter_js`）
- `.github/workflows/ci.yml` 未改，原有 4 包 CI 可直接复用

改动前备份：`/storage/emulated/0/Download/代码测试/_backup_source_mode`

## 启动闪退根因（已修）

已安装的 `MD3Music-source-mode-arm64` APK 里：

- `GeneratedPluginRegistrant` 仍然尝试注册 `io.abner.flutter_js.FlutterJsPlugin`
- 但 `classes.dex` 中没有 `io.abner.flutter_js` 类（R8/插件模块未打进 dex）
- 启动时 `GeneratedPluginRegistrant` 抛 `NoClassDefFoundError`，`catch (Exception)` 接不住 `Error`，进程直接退出

修复方式：

1. `third_party/flutter_js/pubspec.yaml` 移除 `android` 插件平台声明，避免生成注册代码。
2. `android/app/build.gradle.kts` 直接把 `fastdev-jsruntimes-quickjs:0.3.6` AAR 加进 app 依赖，保留 `libfastdev_quickjs_runtime.so`。
3. `android/app/proguard-rules.pro` 增加 `com.fastdev.**` keep，防止 JNI 名字被 R8 改。
4. `.github/workflows/build-source-mode-apk.yml` 增加产物校验：APK 里必须有 `libfastdev_quickjs_runtime.so`，且 `classes.dex` 不能再出现 `io.abner.flutter_js.FlutterJsPlugin`。

需要重新跑一次 `Build Source Mode APK`，旧 APK 不要再用。

## 本地构建

需要 Flutter 3.50 stable（项目 `settings.gradle.kts` 已按 AGP 9.1.1 配置）、JDK 17+、Android SDK 36、NDK 28.2.13676358、CMake 3.22.1。

```bash
flutter clean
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

## GitHub Actions

见 `GITHUB_BUILD.md`。最简流程：

1. 推到 GitHub `main`
2. Actions → `Build Source Mode APK` → `Run workflow`
3. 下载 artifact `MD3Music-source-mode-arm64`

原有 `CI Build` 会打 4 个包并自动建 `ci-<sha>` Release。

## 已知构建风险

1. `third_party/flutter_js` 的 Android 模块已手工改成 `compileSdk 36`、`namespace`、JDK 17。若 AGP 9 对 `kotlinOptions` 报弃用/移除错误，把它改成 `kotlin { compilerOptions { jvmTarget = ... } }`。
2. QuickJS 依赖 JitPack 的 `fastdev-jsruntimes-quickjs:0.3.6`，首次构建需要能访问 `jitpack.io`。
3. QuickJS 原生 `.so` 若未按 16KB page size 对齐，Android 15/16 的 16KB 设备可能安装失败或运行崩溃；需真机验证。
4. 换源模式播放 HTTP 直链时，ExoPlayer 受 Android network security config 限制；HTTPS 直链无此问题。DLNA 走本地代理不受该限制。
5. 本次环境没有 Flutter/JDK/Android SDK，未执行 `flutter pub get`、`flutter analyze`、`flutter build`。已做的校验：26 个 Dart 文件括号/字符串结构检查、`preload_script.js` 的 `node --check`、MD5/AES-128/192/256/RSA PKCS#1 与 Node.js crypto 对照测试。
