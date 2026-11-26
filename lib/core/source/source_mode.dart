/// 全局音源模式。
///
/// **唯一开关**：切换模式 = 切换 [SourceManager] 当前实现对象。
/// 不在业务代码里散落 `if (isScriptMode)`。
enum SourceMode {
  kugou('酷狗模式', '使用内置酷狗后端与 libkugou_server'),
  script('换源模式', '使用导入的 JS 音源脚本');

  const SourceMode(this.label, this.description);

  final String label;
  final String description;

  static SourceMode fromName(String? name) {
    for (final mode in SourceMode.values) {
      if (mode.name == name) return mode;
    }
    return SourceMode.kugou;
  }
}
