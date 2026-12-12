import 'package:material_ui/material_ui.dart';

import '../../core/services/song_download_service.dart';

/// 下载管理：查看已下载歌曲、删除单曲或清空全部。
class DownloadManagerPage extends StatefulWidget {
  const DownloadManagerPage({super.key});

  @override
  State<DownloadManagerPage> createState() => _DownloadManagerPageState();
}

class _DownloadManagerPageState extends State<DownloadManagerPage> {
  List<DownloadedFile>? _files;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final files = await SongDownloadService.listDownloaded();
    if (!mounted) return;
    setState(() => _files = files);
  }

  Future<void> _delete(DownloadedFile file) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await SongDownloadService.deleteDownloaded(file.path);
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearAll() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空下载'),
        content: const Text('确定删除全部已下载歌曲吗？该操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await SongDownloadService.clearAllDownloaded();
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = bytes / 1024;
    var index = 0;
    while (value >= 1024 && index < units.length - 1) {
      value /= 1024;
      index++;
    }
    return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[index]}';
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    final totalBytes =
        files?.fold<int>(0, (sum, file) => sum + file.sizeBytes) ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('下载管理'),
        actions: [
          if ((files?.isNotEmpty ?? false))
            IconButton(
              tooltip: '清空',
              onPressed: _busy ? null : _clearAll,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: files == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: files.isEmpty
                  ? ListView(
                      children: const [
                        SizedBox(height: 120),
                        Icon(Icons.download_done_rounded, size: 56),
                        SizedBox(height: 12),
                        Center(child: Text('暂无下载')),
                        SizedBox(height: 4),
                        Center(
                          child: Text(
                            '在歌曲长按菜单或歌单顶栏「下载全部」中添加下载',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    )
                  : ListView.separated(
                      itemCount: files.length + 1,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return ListTile(
                            dense: true,
                            title: Text('共 ${files.length} 首'),
                            trailing: Text(
                              _formatBytes(totalBytes),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          );
                        }
                        final file = files[index - 1];
                        return ListTile(
                          leading: const Icon(Icons.audio_file_outlined),
                          title: Text(
                            file.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(_formatBytes(file.sizeBytes)),
                          trailing: IconButton(
                            tooltip: '删除',
                            onPressed: _busy ? null : () => _delete(file),
                            icon: const Icon(Icons.delete_outline),
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}
