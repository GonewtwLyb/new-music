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

  SourceMode get mode => _mode;
  bool get isScriptMode => _mode == SourceMode.script;
  bool get fallbackEnabled => _fallbackEnabled;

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

  @override
  void dispose() {
    manager.removeListener(_sync);
    super.dispose();
  }
}
