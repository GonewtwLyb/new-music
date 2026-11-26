import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/source/source_manager.dart';
import '../settings/settings_page.dart';
import '../source_manager/source_settings_page.dart';
import 'play_history_page.dart';

/// 换源模式下的「我的」页：隐藏 VIP / 签到 / 云盘，只留设置、历史、音源管理。
class ScriptUserCenterPage extends StatelessWidget {
  const ScriptUserCenterPage({super.key});

  @override
  Widget build(BuildContext context) {
    final manager = context.watch<SourceManager>();
    final cs = Theme.of(context).colorScheme;
    final active = manager.activeScript;

    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.code, color: cs.onPrimaryContainer),
                    const SizedBox(width: 8),
                    Text(
                      '换源模式',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(color: cs.onPrimaryContainer),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  active == null ? '尚未启用脚本音源' : active.name,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(color: cs.onPrimaryContainer),
                ),
                const SizedBox(height: 4),
                Text(
                  active == null
                      ? '去音源管理导入 .js 脚本'
                      : '${manager.capabilities.length} 项能力 · '
                          '最高 ${active.maxQuality.label}',
                  style: TextStyle(color: cs.onPrimaryContainer),
                ),
                if (active != null && active.description.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    active.description,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: cs.onPrimaryContainer),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          _tile(
            context,
            icon: Icons.swap_horiz,
            title: '音源管理',
            subtitle: '切换模式、导入/测试/删除脚本',
            onTap: () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute(
                builder: (_) => const SourceSettingsPage(),
              ),
            ),
          ),
          _tile(
            context,
            icon: Icons.history,
            title: '播放历史',
            subtitle: '与酷狗模式共用本地历史',
            onTap: () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute(builder: (_) => const PlayHistoryPage()),
            ),
          ),
          _tile(
            context,
            icon: Icons.favorite_border,
            title: '本地收藏',
            subtitle: '已收藏 ${manager.favoriteSongs.length} 首（按音源分键）',
            onTap: () {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('收藏数据已按 platform 分键保存，可在后续收藏页接入'),
                ),
              );
            },
          ),
          _tile(
            context,
            icon: Icons.settings,
            title: '设置',
            subtitle: '播放、音质、外观与实验室功能',
            onTap: () => Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute(builder: (_) => const SettingsPage()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
