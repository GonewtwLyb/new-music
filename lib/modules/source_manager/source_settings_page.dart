import 'package:m3e_core/m3e_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/song_download_service.dart';
import '../../core/source/audio_file_cache_service.dart';
import '../../core/source/music_source.dart';
import '../../core/source/quality_map.dart';
import '../../core/source/script_media_cache_service.dart';
import '../../core/source/source_capabilities.dart';
import '../../core/source/source_manager.dart';
import '../../core/source/source_mode_provider.dart';
import '../../data/repositories/settings_repository.dart';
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
  int _audioCacheBytes = 0;
  int _audioMaxBytes = AudioFileCacheService.kDefaultMaxBytes;
  String? _downloadQuality;
  String _downloadDir = '';
  int _coverCacheBytes = 0;
  int _lyricCacheBytes = 0;

  @override
  void initState() {
    super.initState();
    _reload();
    _loadAudioCache();
    _loadDownloadSettings();
    _loadMediaCache();
  }

  Future<void> _loadDownloadSettings() async {
    final quality = await SettingsRepository().getDownloadQuality();
    String dir = '';
    try {
      dir = await SongDownloadService.targetDirectoryPath();
    } catch (_) {
      // 目录解析失败时不影响其他设置展示。
    }
    if (!mounted) return;
    setState(() {
      _downloadQuality = quality;
      _downloadDir = dir;
    });
  }

  Future<void> _loadMediaCache() async {
    final svc = ScriptMediaCacheService.instance;
    await svc.ensureInit();
    final cover = await svc.coverSizeBytes();
    final lyric = await svc.lyricSizeBytes();
    if (!mounted) return;
    setState(() {
      _coverCacheBytes = cover;
      _lyricCacheBytes = lyric;
    });
  }

  Future<void> _setDownloadQuality(String? value) async {
    await SettingsRepository().setDownloadQuality(value);
    if (!mounted) return;
    setState(() => _downloadQuality = value);
  }

  Future<void> _clearCovers() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ScriptMediaCacheService.instance.clearCovers();
      await _loadMediaCache();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearLyrics() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ScriptMediaCacheService.instance.clearLyrics();
      await _loadMediaCache();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadAudioCache() async {
    final svc = AudioFileCacheService.instance;
    await svc.ensureInit();
    if (!mounted) return;
    setState(() {
      _audioMaxBytes = svc.maxBytes;
      _audioCacheBytes = -1; // 标记加载中，由后续 await 赋值
    });
    final size = await svc.cacheSizeBytes();
    if (!mounted) return;
    setState(() => _audioCacheBytes = size);
  }

  Future<void> _clearAudioCache() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await AudioFileCacheService.instance.clearAll();
      await _loadAudioCache();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 0) return '计算中…';
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    double v = bytes / 1024;
    int i = 0;
    while (v >= 1024 && i < units.length - 1) {
      v /= 1024;
      i++;
    }
    return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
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
            _urlCacheCard(modeProvider, cs),
            const SizedBox(height: 12),
            _prefetchCard(modeProvider, cs),
            const SizedBox(height: 12),
            _downloadSettingsCard(cs),
            const SizedBox(height: 12),
            _mediaCacheCard(cs),
            const SizedBox(height: 12),
            _audioCacheCard(cs),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('播放页显示音源标识'),
              subtitle: const Text('显示当前歌曲的平台、缓存策略与脚本/酷狗来源'),
              value: modeProvider.showSourceBadge,
              onChanged: (value) => _run(
                () => modeProvider.setShowSourceBadge(value),
              ),
            ),
            const SizedBox(height: 12),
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

  Widget _urlCacheCard(SourceModeProvider provider, ColorScheme cs) {
    final strategy = provider.urlCacheStrategy;
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('取链缓存', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text(
              '脚本直链有时效，按你的偏好选择策略：',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            SegmentedButton<UrlCacheStrategy>(
              segments: UrlCacheStrategy.values
                  .map(
                    (s) => ButtonSegment(value: s, label: Text(s.label)),
                  )
                  .toList(),
              selected: {strategy},
              showSelectedIcon: false,
              onSelectionChanged: (selection) => _run(
                () => provider.setUrlCacheStrategy(selection.first),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              switch (strategy) {
                UrlCacheStrategy.instant =>
                  '重播/切回同一首直接秒开，进程结束即失效。',
                UrlCacheStrategy.shortTtl =>
                  '同一首 10 分钟内秒开，超时重新取链，规避直链过期。',
                UrlCacheStrategy.disk =>
                  '把取到的直链存到本地，重启后仍可秒开（落雪风格）。',
              },
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _prefetchCard(SourceModeProvider provider, ColorScheme cs) {
    final count = provider.prefetchCount;
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('预取首数', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text(
              '起播后一次性为后面 N 首在线歌曲预取播放链接，切歌时可直接起播。'
              '换源模式取链有速率限制，取链会串行执行；调小可减少并发与限流。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('预取数量'),
                const Spacer(),
                DropdownButton<int>(
                  value: count,
                  underline: const SizedBox.shrink(),
                  items: List<int>.generate(7, (i) => i)
                      .map(
                        (n) => DropdownMenuItem(
                          value: n,
                          child: Text(n == 0 ? '关闭' : '$n 首'),
                        ),
                      )
                      .toList(),
                  onChanged: (value) async {
                    if (value == null) return;
                    await provider.setPrefetchCount(value);
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _audioCacheCard(ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('音频缓存（离线播放）',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text(
              '换源模式下所有平台的歌曲边播边缓存整曲音频（含酷狗官方），'
              '下次直接播放本地文件、无需联网。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('已占用'),
                const SizedBox(width: 8),
                Text(
                  _formatBytes(_audioCacheBytes),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                TextButton(
                  onPressed: _busy ? null : _clearAudioCache,
                  child: const Text('清除'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                const Text('容量上限'),
                const Spacer(),
                DropdownButton<int>(
                  value: AudioFileCacheService.maxBytesOptions
                          .contains(_audioMaxBytes)
                      ? _audioMaxBytes
                      : AudioFileCacheService.kDefaultMaxBytes,
                  underline: const SizedBox.shrink(),
                  items: AudioFileCacheService.maxBytesOptions
                      .map(
                        (b) => DropdownMenuItem(
                          value: b,
                          child: Text(_formatBytes(b)),
                        ),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (value) async {
                          if (value == null) return;
                          await AudioFileCacheService.instance
                              .setMaxBytes(value);
                          await _loadAudioCache();
                        },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _downloadSettingsCard(ColorScheme cs) {
    final maxQuality = _manager.maxSupportedQuality;
    final items = <DropdownMenuItem<String?>>[
      DropdownMenuItem(
        value: null,
        child: Text('跟随音源最高（${maxQuality.label}）'),
      ),
      ...AudioQuality.values.map(
        (q) => DropdownMenuItem<String?>(value: q.value, child: Text(q.label)),
      ),
    ];
    final selected =
        items.any((item) => item.value == _downloadQuality) ? _downloadQuality : null;
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('下载设置', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text(
              '单曲与批量下载使用的音质；未选择时跟随当前音源最高音质。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('下载音质'),
                const Spacer(),
                DropdownButton<String?>(
                  value: selected,
                  underline: const SizedBox.shrink(),
                  items: items,
                  onChanged: (value) => _setDownloadQuality(value),
                ),
              ],
            ),
            if (_downloadDir.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text('保存位置', style: TextStyle(fontSize: 12)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _downloadDir,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _mediaCacheCard(ColorScheme cs) {
    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('媒体缓存', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text(
              '封面与歌词会缓存到本地，重播秒开并可离线显示。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            _cacheRow('封面缓存', _coverCacheBytes, _busy ? null : _clearCovers),
            const SizedBox(height: 4),
            _cacheRow('歌词缓存', _lyricCacheBytes, _busy ? null : _clearLyrics),
          ],
        ),
      ),
    );
  }

  Widget _cacheRow(String label, int bytes, VoidCallback? onClear) {
    return Row(
      children: [
        Text(label),
        const SizedBox(width: 8),
        Text(
          _formatBytes(bytes),
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const Spacer(),
        TextButton(onPressed: onClear, child: const Text('清除')),
      ],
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
              onPressed: _busy ? null : _showOnlineImportSheet,
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('在线导入'),
            ),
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
                '还没有脚本。点「在线导入」填链接，或「从文件导入」选择 .js，也可粘贴代码。',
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
                  case 'edit':
                    _showImportSheet(editing: script);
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
                const PopupMenuItem(value: 'edit', child: Text('编辑')),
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

  /// 导入后对比「脚本声明能力」与「引擎实测能力」，差异较大时提示用户。
  ///
  /// 落雪风格源常在注释里声明 search/rank 等目录能力，但实际只提供
  /// 取链/歌词/封面，目录请求仍由酷狗兜底；提示可避免误以为已生效。
  Future<void> _showCapabilityDiff() async {
    final declared = _manager.scriptDeclaredCapabilities;
    final probed = await _manager.ensureScriptProbedCapabilities();
    if (!mounted) return;
    final missing = declared.difference(probed);
    final extra = probed.difference(declared);
    if (missing.isEmpty && extra.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('能力探测结果'),
        content: Text(
          [
            '脚本声明能力：${declared.map((c) => c.label).join('、')}',
            '实测可用能力：${probed.isEmpty ? '无（仅取链）' : probed.map((c) => c.label).join('、')}',
            if (missing.isNotEmpty)
              '声明但未生效：${missing.map((c) => c.label).join('、')}'
                  '（将由酷狗兜底）',
            if (extra.isNotEmpty)
              '未声明但检测到：${extra.map((c) => c.label).join('、')}',
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 在线导入（参考落雪）：填音源 URL，抓取并导入。
  /// 链接可直接返回 .js 源码，也可返回 JSON 订阅列表（自动逐个导入）。
  Future<void> _showOnlineImportSheet() async {
    final urlController = TextEditingController();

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
                '在线导入音源',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const Text(
                '粘贴音源脚本的 http/https 链接。若为落雪风格 JSON 订阅列表，'
                '将逐个抓取其中的脚本导入。',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '音源链接',
                  hintText: 'https://example.com/source.js',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: () async {
                    final url = urlController.text.trim();
                    if (url.isEmpty) return;
                    Navigator.of(sheetContext).pop();
                    await _run(() async {
                      final imported = await _manager.importScriptFromUrl(url);
                      if (imported.isEmpty) return;
                      await _showCapabilityDiff();
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('已导入 ${imported.length} 个音源')),
                        );
                      }
                    });
                  },
                  icon: const Icon(Icons.cloud_download_outlined),
                  label: const Text('导入'),
                ),
              ),
            ],
          ),
        );
      },
    );

    urlController.dispose();
  }

  Future<void> _showImportSheet({ScriptManifest? editing}) async {
    // 编辑模式：先读出原脚本正文与文件名预填，读取失败直接提示返回。
    String initialCode = '';
    String initialFileName = 'my-source.js';
    if (editing != null) {
      try {
        initialCode = await _manager.getScriptCode(editing.id);
        initialFileName = editing.fileName;
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.toString())),
          );
        }
        return;
      }
    }
    if (!mounted) return;
    final controller = TextEditingController(text: initialCode);
    final fileNameController = TextEditingController(text: initialFileName);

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
                editing == null ? '导入 JS 音源' : '编辑音源',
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
                  if (editing == null) ...[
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
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        final code = controller.text.trim();
                        if (code.isEmpty) return;
                        final fileName = fileNameController.text.trim().isEmpty
                            ? (editing?.fileName ?? 'my-source.js')
                            : fileNameController.text.trim();
                        Navigator.of(sheetContext).pop();
                        await _run(() async {
                          if (editing != null) {
                            final manifest = await _manager.editScript(
                              oldId: editing.id,
                              code: code,
                              fileName: fileName,
                            );
                            if (manifest != null) await _showCapabilityDiff();
                            return;
                          }
                          final manifest = await _manager.importScript(
                            code: code,
                            fileName: fileName,
                          );
                          if (manifest != null) {
                            await _manager.activateScript(manifest.id);
                            await _showCapabilityDiff();
                          }
                        });
                      },
                      icon: const Icon(Icons.save_outlined),
                      label: Text(editing == null ? '保存并启用' : '保存'),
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
