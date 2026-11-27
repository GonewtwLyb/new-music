import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/source/source_manager.dart';
import '../core/theme/app_dimens.dart';
import '../providers/kugou_provider.dart';
import '../sources/lx/lx_platform.dart';

/// 换源模式下的内置平台选择栏（落雪 kw/kg/tx/wy/mg）。
///
/// 只有换源模式才显示；酷狗模式完全保持原有界面与行为。
/// 切换后由 [KugouProvider.setLxPlatform] 清空目录缓存，
/// 调用方可通过 [onChanged] 立刻重新拉取当前页数据。
class LxPlatformBar extends StatelessWidget {
  const LxPlatformBar({super.key, this.onChanged, this.padding});

  final ValueChanged<LxPlatform>? onChanged;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final scriptMode = context.watch<SourceManager>().isScriptMode;
    if (!scriptMode) return const SizedBox.shrink();
    final provider = context.watch<KugouProvider>();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding ??
          const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
      child: Row(
        children: [
          for (final platform in LxPlatform.values)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.sm),
              child: ChoiceChip(
                label: Text(platform.label),
                selected: provider.lxPlatform == platform,
                onSelected: (_) {
                  if (provider.lxPlatform == platform) return;
                  provider.setLxPlatform(platform);
                  onChanged?.call(platform);
                },
              ),
            ),
        ],
      ),
    );
  }
}
