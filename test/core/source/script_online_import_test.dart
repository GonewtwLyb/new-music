import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/sources/script/script_repository.dart';

/// 在线导入的纯逻辑单测：订阅解析与缺省文件名（不触网、不落盘）。
void main() {
  final repo = ScriptRepository();

  group('parseSubscription', () {
    test('普通 JS 脚本（非 JSON 列表）返回 null', () {
      expect(repo.parseSubscription('function search() {}'), isNull);
    });

    test('以 { 开头但非法 JSON 回退为 null', () {
      // 脚本首字符是 { 但不是合法 JSON（含注释），应识别为普通脚本。
      const body = '{\n  // 这是脚本正文，不是 JSON\n  var a = 1;\n}';
      expect(repo.parseSubscription(body), isNull);
    });

    test('JSON 数组形式 [{name,url}]', () {
      final subs = repo.parseSubscription(
        '[{"name":"源A","url":"https://a/x.js"},{"url":"https://b/y.js"}]',
      );
      expect(subs, isNotNull);
      expect(subs!.length, 2);
      expect(subs[0].name, '源A');
      expect(subs[0].url, 'https://a/x.js');
      expect(subs[1].name, '');
    });

    test('对象形式 {sources:[...]}', () {
      final subs = repo.parseSubscription(
        '{"sources":[{"name":"源C","url":"https://c/z.js"}]}',
      );
      expect(subs, isNotNull);
      expect(subs!.single.url, 'https://c/z.js');
    });

    test('空 url 的条目被跳过', () {
      final subs = repo.parseSubscription(
        '[{"name":"坏","url":""},{"name":"好","url":"https://g/a.js"}]',
      );
      expect(subs, isNotNull);
      expect(subs!.length, 1);
      expect(subs.single.name, '好');
    });

    test('JSON 数组但无有效 url 时返回空列表（非 null）', () {
      final subs = repo.parseSubscription('[{"name":"无链接"}]');
      expect(subs, isNotNull);
      expect(subs, isEmpty);
    });
  });

  group('fileNameFromUrl', () {
    test('普通末段自动补 .js', () {
      expect(repo.fileNameFromUrl('https://x.com/repo/source'), 'source.js');
    });

    test('已带 .js / .txt 后缀保留', () {
      expect(repo.fileNameFromUrl('https://x.com/a/b.js'), 'b.js');
      expect(repo.fileNameFromUrl('https://x.com/a/b.txt'), 'b.txt');
    });

    test('无法解析路径时回退默认名', () {
      expect(repo.fileNameFromUrl('https://x.com/'), 'online-source.js');
    });
  });
}
