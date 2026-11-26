# 用 GitHub Actions 打换源模式 APK

项目里已经有两套工作流，不需要自己从头写：

- `.github/workflows/build-source-mode-apk.yml`：手动触发，只打一个标准 lite arm64 包，最快。
- `.github/workflows/ci.yml`：推送 main/master 自动打 4 个包，并自动创建 `ci-<sha>` Release。

## 1. 上传到 GitHub

在项目根目录：

```bash
git init
git add .
git commit -m "feat: dual source mode (kugou + script)"
git branch -M main
git remote add origin https://github.com/<你的用户名>/<仓库名>.git
git push -u origin main
```

如果仓库已经存在，先 `git remote -v` 看有没有 origin；有就：

```bash
git add .
git commit -m "feat: dual source mode"
git push
```

也可以直接在 GitHub 网页 `Add file → Upload files` 上传整个项目，但 2900+ 文件用网页会很慢，建议 git 推送。

## 2. 打开 Actions 权限

仓库 → `Settings` → `Actions` → `General`：

- `Workflow permissions` 选 `Read and write permissions`（`ci.yml` 要创建 Release，需要写权限）。
- 保存。

## 3. 触发构建

### 方式 A：只打一个包（推荐先验证）

1. 仓库页 → `Actions`
2. 左侧选 `Build Source Mode APK`
3. 右侧 `Run workflow` → 选 `main` → `Run workflow`
4. 等 20–40 分钟
5. 进入这次 run，页面底部 `Artifacts` 下载 `MD3Music-source-mode-arm64`

### 方式 B：走现有完整 CI

1. 仓库页 → `Actions` → `CI Build`
2. `Run workflow`
3. 构建完成后：
   - `Artifacts` 里有 4 个 APK（标准版 / 随身听兼容版 / TV 64 / TV 32）
   - 同时会自动创建一个 `ci-<commit>` Release，直接下 APK 更方便

## 4. 安装

下载 arm64 APK 后：

```bash
adb uninstall com.md3music.md3music
adb install -r MD3Music-source-mode-arm64.apk
```

> 如果之前装过闪退的旧包，必须先卸载：GitHub 每次运行如果没有固定 release keystore，会用该 runner 新生成的 debug keystore，签名不同，覆盖安装会报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`。

或手机文件管理器点开 APK 安装。没有签名密钥时项目会用 debug keystore 兜底，可以直接安装。

## 4.1 启动闪退已修

旧包启动闪退的原因：`GeneratedPluginRegistrant` 仍注册 `io.abner.flutter_js.FlutterJsPlugin`，但 `classes.dex` 里没有这个类，启动时抛 `NoClassDefFoundError`（`catch (Exception)` 接不住 `Error`）。

修复后：

- `flutter_js` 不再作为 Android 插件注册
- `libfastdev_quickjs_runtime.so` 改由 app 的 `fastdev-jsruntimes-quickjs:0.3.6` AAR 提供
- workflow 会检查 APK：必须有 `libfastdev_quickjs_runtime.so`，且 `classes.dex` 不能出现 `io.abner.flutter_js.FlutterJsPlugin`，否则构建直接失败

## 5. 首次构建注意

- 首次要下载 Flutter、Gradle、Android SDK、JitPack 的 QuickJS AAR，20–40 分钟正常。
- `flutter_js` 已经 vendor 到 `third_party/flutter_js`，并改成了：
  - `compileSdk 36`
  - `namespace io.abner.flutter_js`
  - 移除旧 AGP 7.3.1 buildscript
  - manifest 移除 `package` 属性
- 如果构建失败，先看失败步骤的 Gradle 日志；最常见是：
  - Android SDK 36 / NDK 28.2.13676358 没装全
  - `jitpack.io` 拉取 QuickJS AAR 超时
  - Kotlin/AGP 对 vendored 插件的 `kotlinOptions` 报弃用错误（改成 `kotlin { compilerOptions { jvmTarget = ... } }`）

## 6. 本地构建对应命令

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
