import 'package:material_ui/material_ui.dart';

import '../../services/netease/netease_account_service.dart';

/// 弹出网易云 Cookie 登录面板。返回 true 表示登录成功。
Future<bool> showNeteaseLoginSheet(BuildContext context) async {
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _NeteaseLoginSheet(),
  );
  return ok ?? false;
}

class _NeteaseLoginSheet extends StatefulWidget {
  const _NeteaseLoginSheet();

  @override
  State<_NeteaseLoginSheet> createState() => _NeteaseLoginSheetState();
}

class _NeteaseLoginSheetState extends State<_NeteaseLoginSheet> {
  final TextEditingController _controller = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '请先粘贴网易云 Cookie');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await NeteaseAccountService.instance.loginWithCookie(raw);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on NeteaseAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = '登录失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 4,
        bottom: media.viewInsets.bottom + media.padding.bottom + 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.music_note, color: cs.primary),
              const SizedBox(width: 8),
              Text(
                '登录网易云音乐',
                style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '获取 Cookie 的方法：\n'
              '1. 用浏览器打开 music.163.com 并完成登录；\n'
              '2. 按 F12 →「网络/Network」，刷新页面，选中任一 ymusic 请求；\n'
              '3. 复制请求头里的 Cookie（需包含 MUSIC_U），粘贴到下方。',
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.5),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            minLines: 3,
            maxLines: 6,
            enabled: !_submitting,
            style: tt.bodySmall,
            decoration: InputDecoration(
              hintText: 'MUSIC_U=...; __csrf=...; os=pc;',
              border: const OutlineInputBorder(),
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _submitting ? null : _submit,
            icon: _submitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login),
            label: Text(_submitting ? '登录中…' : '登录'),
          ),
          const SizedBox(height: 4),
          Text(
            '仅本机保存，用于同步你的歌单、每日推荐与喜欢的音乐。',
            textAlign: TextAlign.center,
            style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
