import 'package:flutter/foundation.dart';

import 'source_manager.dart';
import 'source_mode.dart';

export 'source_mode.dart';

/// UI 侧模式入口。
///
/// 唯一真相仍在 [SourceManager]；本类只做 `ChangeNotifier` 投影，
/// 避免页面直接写 SharedPreferences。
class SourceModeProvider extends ChangeNotifier {
  SourceModeProvider({SourceManager? manager})
      : manager = manager ?? SourceManager.instance {
    this.manager.addListener(_sync);
    ready = this.manager.ensureInitialized().then((_) {
      _sync();
    }).catchError((Object error) {
      debugPrint('[SourceModeProvider] 初始化失败: $error');
    });
  }

  final SourceManager manager;

  late final Future<void> ready;

  SourceMode _mode = SourceMode.kugou;
  bool _fallbackEnabled = true;
  bool _showSourceBadge = true;
  UrlCacheStrategy _urlCacheStrategy = UrlCacheStrategy.instant;
  int _prefetchCount = 3;

  SourceMode get mode => _mode;
  bool get isScriptMode => _mode == SourceMode.script;
  bool get fallbackEnabled => _fallbackEnabled;
  bool get showSourceBadge => _showSourceBadge;
  UrlCacheStrategy get urlCacheStrategy => _urlCacheStrategy;
  int get prefetchCount => _prefetchCount;

  void _sync() {
    var changed = false;
    if (_mode != manager.mode) {
      _mode = manager.mode;
      changed = true;
    }
    if (_fallbackEnabled != manager.fallbackEnabled) {
      _fallbackEnabled = manager.fallbackEnabled;
      changed = true;
    }
    if (_showSourceBadge != manager.showSourceBadge) {
      _showSourceBadge = manager.showSourceBadge;
      changed = true;
    }
    if (_urlCacheStrategy != manager.urlCacheStrategy) {
      _urlCacheStrategy = manager.urlCacheStrategy;
      changed = true;
    }
    if (_prefetchCount != manager.prefetchCount) {
      _prefetchCount = manager.prefetchCount;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  Future<void> setMode(SourceMode mode) async {
    await manager.setMode(mode);
    _sync();
  }

  Future<void> setFallbackEnabled(bool value) async {
    await manager.setFallbackEnabled(value);
    _sync();
  }

  Future<void> setUrlCacheStrategy(UrlCacheStrategy value) async {
    await manager.setUrlCacheStrategy(value);
    _sync();
  }

  Future<void> setShowSourceBadge(bool value) async {
    await manager.setShowSourceBadge(value);
    _sync();
  }

  Future<void> setPrefetchCount(int value) async {
    await manager.setPrefetchCount(value);
    _sync();
  }

  @override
  void dispose() {
    manager.removeListener(_sync);
    super.dispose();
  }
}
