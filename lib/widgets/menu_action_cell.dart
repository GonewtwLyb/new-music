import 'package:material_ui/material_ui.dart';

/// 播放器更多菜单中的宫格动作单元：上方 icon、下方文字。
/// 用于将均衡器 / 定时关闭 / 投屏 等横向排列在同一行（MD3E 容器分组）。
class MenuActionCell extends StatelessWidget {
  const MenuActionCell({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.enabled = true,
  });

  /// 单元图标。
  final IconData icon;

  /// 单元下方文字。
  final String label;

  /// 激活态：为 true 时 icon 与文字用主题色 primary 高亮。
  final bool active;

  /// 点击回调（调用方负责先关闭当前弹层再执行动作）。
  final VoidCallback onTap;

  /// 是否允许点击。禁用时保留入口但以灰色显示。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final color = !enabled
        ? colorScheme.onSurface.withValues(alpha: 0.38)
        : active
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 26, color: color),
              const SizedBox(height: 4),
              Text(
                label,
                style: textTheme.labelMedium?.copyWith(color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 网易云风格的竖排动作行：左侧图标 + 文字，右侧可选灰色说明值
/// （如歌手名 / 专辑名 / 评论数）。
///
/// 与 [MenuActionCell]（宫格）并存：歌曲详情菜单改用本竖排列表样式，
/// 播放页右上角等其它宫格菜单仍沿用 [MenuActionCell]，互不影响。
class MenuActionRow extends StatelessWidget {
  const MenuActionRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.enabled = true,
    this.trailing,
  });

  /// 行首图标。
  final IconData icon;

  /// 主文字。
  final String label;

  /// 点击回调（调用方负责先关闭当前弹层再执行动作）。
  final VoidCallback onTap;

  /// 激活态：为 true 时图标与文字用主题色 primary 高亮。
  final bool active;

  /// 是否允许点击。禁用时保留入口但以灰色显示。
  final bool enabled;

  /// 右侧灰色说明文字（歌手 / 专辑 / 计数等），为空则不显示。
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final disabledColor = cs.onSurface.withValues(alpha: 0.38);
    final iconColor = !enabled
        ? disabledColor
        : active
        ? cs.primary
        : cs.onSurfaceVariant;
    final labelColor = !enabled
        ? disabledColor
        : active
        ? cs.primary
        : cs.onSurface;
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: [
            Icon(icon, size: 22, color: iconColor),
            const SizedBox(width: 18),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tt.titleSmall?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: labelColor,
                ),
              ),
            ),
            if (trailing != null && trailing!.isNotEmpty) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 170),
                child: Text(
                  trailing!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
