import 'package:m3e_core/m3e_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/source/music_source.dart';
import '../../core/source/source_capabilities.dart';
import '../../core/source/source_manager.dart';
import '../../core/source/source_mode_provider.dart';
import '../../sources/script/script_models.dart';

/// 音源管理页：模式切换、脚本导入/启用/测试/删除、能力总览。
class SourceSettingsPage extends StatefulWidget {
  const SourceSettingsPage({super.key});

  @override
  State<SourceSettingsPage> createState() => _SourceSettingsPageState();
}

class _SourceSettingsPageState extends State<SourceSettingsPage> {
  final SourceManager _manager = SourceManager.instance;

  List<ScriptManifest> _scripts = const [];
  bool _busy = false;
  String? _activeId;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      await _manager.ensureInitialized();
    } catch (e) {
      debugPrint('[SourceSettingsPage] 初始化失败: $e');
    }
    if (!mounted) return;
    setState(() {
      _scripts = _manager.scripts;
      _activeId = _manager.activeScript?.id;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      await _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final modeProvider = context.watch<SourceModeProvider>();
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('音源设置'),
        actions: [
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _modeCard(modeProvider, cs),
          const SizedBox(height: 12),
          _healthBanner(),
          const SizedBox(height: 12),
          if (modeProvider.isScriptMode) ...[
            _activeSourceCard(cs),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('取链失败自动回落酷狗'),
              subtitle: const Text('按歌名 + 歌手搜索最佳匹配，默认开启'),
              value: modeProvider.fallbackEnabled,
              onChanged: (value) => _run(
                () => modeProvider.setFallbackEnabled(value),
              ),
            ),
            const SizedBox(height: 8),
            _scriptSection(cs),
            const SizedBox(height: 12),
            _capabilityCard(cs),
          ] else
            _kugouHint(cs),
        ],
      ),
    );
  }

  Widget _modeCard(SourceModeProvider provider, ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('播放模式', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            SegmentedButton<SourceMode>(
              segments: const [
                ButtonSegment(
                  value: SourceMode.kugou,
                  label: Text('酷狗模式'),
                  icon: Icon(Icons.cloud_outlined),
                ),
                ButtonSegment(
                  value: SourceMode.script,
                  label: Text('换源模式'),
                  icon: Icon(Icons.code),
                ),
              ],
              selected: {provider.mode},
              onSelectionChanged: (selection) => _run(
                () => provider.setMode(selection.first),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              provider.mode.description,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _healthBanner() {
    return StreamBuilder<SourceHealth>(
      stream: _manager.health,
      initialData: _manager.lastHealth,
      builder: (context, snapshot) {
        final health = snapshot.data ?? SourceHealth.unknown();
        final (icon, color) = switch (health.status) {
          SourceHealthStatus.healthy => (Icons.check_circle, Colors.green),
          SourceHealthStatus.degraded => (Icons.warning_amber, Colors.orange),
          SourceHealthStatus.down => (Icons.error_outline, Colors.red),
          SourceHealthStatus.unknown => (Icons.help_outline, Colors.grey),
        };
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  health.message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _activeSourceCard(ColorScheme cs) {
    final active = _manager.activeScript;
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: ListTile(
        leading: const Icon(Icons.music_note),
        title: Text(active?.name ?? '未启用脚本'),
        subtitle: Text(
          active == null
              ? '导入 .js 音源脚本后在此启用'
              : '作者 ${active.author.isEmpty ? '未知' : active.author} · '
                  'v${active.version.isEmpty ? '-' : active.version} · '
                  '最高 ${active.maxQuality.label}',
        ),
        trailing: FilledButton.tonal(
          onPressed: _busy ? null : _showImportSheet,
          child: const Text('导入'),
        ),
      ),
    );
  }

  Widget _kugouHint(ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          '酷狗模式保持原路径：登录、云盘、私人 FM、一起听、评论、蝰蛇母带均可用。'
          '换源模式不会修改酷狗数据，也不会把脚本 URL 传给酷狗模块。',
        ),
      ),
    );
  }

  Widget _scriptSection(ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('已导入音源', style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                        final manifest =
                            await _manager.importScriptFromFile();
                        if (manifest != null) await _activate(manifest.id);
                      }),
              icon: const Icon(Icons.file_open_outlined),
              label: const Text('从文件导入'),
            ),
          ],
        ),
        if (_scripts.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                '还没有脚本。点右上角「导入」粘贴代码，或从文件选择 .js。',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          M3EReorderableDismissibleList(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _scripts.length,
            keyBuilder: (index) => ValueKey(_scripts[index].id),
            onReorder: _reorder,
            // 关掉卡片自绘的背景/圆角/滑动：行内是自带样式的 Card + ListTile，
            // 本列表只做排序，没有滑动删除。
            style: M3EDismissibleCardStyle(
              outerRadius: 0,
              innerRadius: 0,
              gap: 0,
              padding: EdgeInsets.zero,
              color: Colors.transparent,
              direction: DismissDirection.none,
            ),
            itemBuilder: (context, index) => _scriptTile(_scripts[index], cs),
          ),
      ],
    );
  }

  /// 拖拽排序：把 [oldIndex] 的脚本移动到 [newIndex]，并按新顺序持久化。
  Future<void> _reorder(int oldIndex, int newIndex) async {
    if (_busy) return;
    if (oldIndex < 0 || oldIndex >= _scripts.length) return;
    final ids = _scripts.map((script) => script.id).toList();
    final moved = ids.removeAt(oldIndex);
    // 与 ReorderableListView 一致：向下拖动时插入位需要 -1。
    final adjusted = (newIndex > oldIndex ? newIndex - 1 : newIndex)
        .clamp(0, ids.length);
    ids.insert(adjusted, moved);
    await _run(() => _manager.reorderScripts(ids));
  }

  Widget _scriptTile(ScriptManifest script, ColorScheme cs) {
    final active = script.id == _activeId;
    return Card(
      elevation: 0,
      color: active ? cs.primaryContainer : cs.surfaceContainer,
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(
          active ? Icons.radio_button_checked : Icons.radio_button_off,
          color: active ? cs.primary : cs.onSurfaceVariant,
        ),
        title: Text(script.name),
        subtitle: Text(
          [
            if (script.author.isNotEmpty) script.author,
            if (script.version.isNotEmpty) 'v${script.version}',
            '${script.capabilities.length} 项能力',
            '最高 ${script.maxQuality.label}',
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: _busy ? null : () => _activate(script.id),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.drag_handle, size: 20, color: cs.onSurfaceVariant),
            PopupMenuButton<String>(
              enabled: !_busy,
              onSelected: (value) {
                switch (value) {
                  case 'test':
                    _test(script.id);
                  case 'delete':
                    _confirmDelete(script);
                  case 'toggle':
                    _run(
                      () => _manager.setScriptEnabled(
                        script.id,
                        !script.enabled,
                      ),
                    );
                }
              },
              itemBuilder: (context) => [
                const PopupMenuItem(value: 'test', child: Text('测试连接')),
                PopupMenuItem(
                  value: 'toggle',
                  child: Text(script.enabled ? '停用' : '启用'),
                ),
                const PopupMenuItem(value: 'delete', child: Text('删除')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _capabilityCard(ColorScheme cs) {
    final caps = _manager.capabilities.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('能力总览', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (caps.isEmpty)
              const Text('当前没有可用音源能力')
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: caps
                    .map((cap) => Chip(label: Text(cap.label)))
                    .toList(),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _activate(String id) async {
    await _run(() async {
      await _manager.activateScript(id);
      _activeId = id;
    });
  }

  Future<void> _test(String id) async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await _manager.testScript(id);
    if (!mounted) return;
    setState(() => _busy = false);
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(result.ok ? '测试通过' : '测试失败'),
        content: Text(
          [
            result.message,
            if (result.elapsed != null)
              '耗时 ${result.elapsed!.inMilliseconds} ms',
            if (result.sampleCount > 0) '样本 ${result.sampleCount} 首',
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('好'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(ScriptManifest script) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除音源'),
        content: Text('确定删除「${script.name}」？脚本文件会一并删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _run(() => _manager.deleteScript(script.id));
    }
  }

  Future<void> _showImportSheet() async {
    final controller = TextEditingController();
    final fileNameController = TextEditingController(text: 'my-source.js');

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 16,
            bottom: MediaQuery.viewInsetsOf(sheetContext).bottom + 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '导入 JS 音源',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const Text(
                '支持落雪风格：search / getMusicUrl / getMusicLyric / getCover / '
                'getRank / getRecommend / getPlaylist，或 source 对象。'
                '顶部可写 /** @name @author @version @capabilities @qualities */。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: fileNameController,
                decoration: const InputDecoration(
                  labelText: '文件名',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                minLines: 8,
                maxLines: 14,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                decoration: const InputDecoration(
                  labelText: '脚本内容',
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        Navigator.of(sheetContext).pop();
                        await _run(() async {
                          final manifest =
                              await _manager.importScriptFromFile();
                          if (manifest != null) {
                            await _manager.activateScript(manifest.id);
                          }
                        });
                      },
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('从文件导入'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        final code = controller.text.trim();
                        if (code.isEmpty) return;
                        Navigator.of(sheetContext).pop();
                        await _run(() async {
                          final manifest = await _manager.importScript(
                            code: code,
                            fileName: fileNameController.text.trim().isEmpty
                                ? 'my-source.js'
                                : fileNameController.text.trim(),
                          );
                          if (manifest != null) {
                            await _manager.activateScript(manifest.id);
                          }
                        });
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('保存并启用'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );

    controller.dispose();
    fileNameController.dispose();
  }
}
