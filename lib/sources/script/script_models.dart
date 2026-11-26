import '../../core/source/music_source.dart';
import '../../core/source/quality_map.dart';
import '../../core/source/source_capabilities.dart';

class ScriptManifest {
  final String id;
  final String name;
  final String fileName;
  final String author;
  final String version;
  final String description;
  final Set<Cap> capabilities;
  final List<String> qualities;
  final bool enabled;
  final DateTime importedAt;
  final DateTime updatedAt;
  final DateTime? lastTestAt;
  final String? lastError;

  const ScriptManifest({
    required this.id,
    required this.name,
    required this.fileName,
    required this.author,
    required this.version,
    required this.description,
    required this.capabilities,
    required this.qualities,
    required this.enabled,
    required this.importedAt,
    required this.updatedAt,
    this.lastTestAt,
    this.lastError,
  });

  AudioQuality get maxQuality {
    var max = AudioQuality.standard;
    for (final quality in qualities) {
      final parsed = audioQualityFromScript(quality);
      if (parsed != null && parsed.rank > max.rank) max = parsed;
    }
    return qualities.isEmpty ? AudioQuality.flac : max;
  }

  ScriptManifest copyWith({
    String? name,
    String? author,
    String? version,
    String? description,
    Set<Cap>? capabilities,
    List<String>? qualities,
    bool? enabled,
    DateTime? updatedAt,
    DateTime? lastTestAt,
    String? lastError,
    bool clearError = false,
  }) {
    return ScriptManifest(
      id: id,
      name: name ?? this.name,
      fileName: fileName,
      author: author ?? this.author,
      version: version ?? this.version,
      description: description ?? this.description,
      capabilities: capabilities ?? this.capabilities,
      qualities: qualities ?? this.qualities,
      enabled: enabled ?? this.enabled,
      importedAt: importedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastTestAt: lastTestAt ?? this.lastTestAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'fileName': fileName,
        'author': author,
        'version': version,
        'description': description,
        'capabilities': capabilities.map((e) => e.name).toList(),
        'qualities': qualities,
        'enabled': enabled,
        'importedAt': importedAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'lastTestAt': lastTestAt?.millisecondsSinceEpoch,
        'lastError': lastError,
      };

  factory ScriptManifest.fromJson(Map<String, dynamic> json) {
    final caps = <Cap>{};
    for (final raw in (json['capabilities'] as List? ?? const [])) {
      final cap = Cap.values.where((c) => c.name == raw.toString()).firstOrNull;
      if (cap != null) caps.add(cap);
    }
    return ScriptManifest(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '未命名音源',
      fileName: json['fileName']?.toString() ?? '',
      author: json['author']?.toString() ?? '',
      version: json['version']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      capabilities: caps,
      qualities: (json['qualities'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(),
      enabled: json['enabled'] as bool? ?? true,
      importedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['importedAt'] as num?)?.toInt() ?? 0,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['updatedAt'] as num?)?.toInt() ?? 0,
      ),
      lastTestAt: json['lastTestAt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (json['lastTestAt'] as num).toInt(),
            ),
      lastError: json['lastError']?.toString(),
    );
  }

  factory ScriptManifest.fromCode({
    required String id,
    required String code,
    required String fileName,
  }) {
    final name = _meta(code, 'name') ??
        fileName.replaceAll(RegExp(r'\.(js|txt)$', caseSensitive: false), '');
    final author = _meta(code, 'author') ?? '';
    final version = _meta(code, 'version') ?? '';
    final description = _meta(code, 'description') ?? '';

    final rawCaps = _meta(code, 'capabilities');
    var caps = _parseCaps(rawCaps);
    if (caps.isEmpty) caps = _inferCaps(code);

    final rawQualities = _meta(code, 'qualities');
    var qualities = _parseQualities(rawQualities);
    if (qualities.isEmpty) {
      qualities = const ['128', '320', 'flac', 'flac24bit'];
    }

    final now = DateTime.now();
    return ScriptManifest(
      id: id,
      name: name,
      fileName: fileName,
      author: author,
      version: version,
      description: description,
      capabilities: caps,
      qualities: qualities,
      enabled: true,
      importedAt: now,
      updatedAt: now,
    );
  }

  static String? _meta(String code, String key) {
    final match = RegExp(
      '@$key\\s+([^\\r\\n*]+)',
      caseSensitive: false,
    ).firstMatch(code);
    final value = match?.group(1)?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  static Set<Cap> _parseCaps(String? raw) {
    if (raw == null || raw.trim().isEmpty) return {};
    final caps = <Cap>{};
    for (final token in raw.split(RegExp(r'[,，\s]+'))) {
      final value = token.trim();
      if (value.isEmpty) continue;
      for (final cap in Cap.values) {
        if (cap.name.toLowerCase() == value.toLowerCase()) {
          caps.add(cap);
          break;
        }
      }
    }
    return caps;
  }

  static Set<Cap> _inferCaps(String code) {
    final caps = <Cap>{};
    const markers = <String, Cap>{
      'search': Cap.search,
      'getMusicUrl': Cap.songUrl,
      'musicUrl': Cap.songUrl,
      'getMusicLyric': Cap.lyric,
      'getCover': Cap.cover,
      'getRank': Cap.rankList,
      'getRankList': Cap.rankList,
      'getFeatured': Cap.featured,
      'getRecommend': Cap.dailyPublic,
      'getPlaylist': Cap.playlistDetail,
    };
    for (final entry in markers.entries) {
      if (RegExp('\\b${entry.key}\\b').hasMatch(code)) {
        caps.add(entry.value);
      }
    }
    if (caps.isEmpty) {
      caps.addAll({Cap.search, Cap.songUrl});
    }
    return caps;
  }

  static List<String> _parseQualities(String? raw) {
    if (raw == null || raw.trim().isEmpty) return [];
    final result = <String>[];
    for (final token in raw.split(RegExp(r'[,，\s]+'))) {
      final value = token.trim().toLowerCase();
      if (value.isEmpty) continue;
      final parsed = audioQualityFromScript(value);
      if (parsed == null) continue;
      final code = parsed.scriptQuality;
      if (!result.contains(code)) result.add(code);
    }
    return result;
  }
}

class ScriptTestResult {
  final bool ok;
  final String message;
  final Duration? elapsed;
  final int sampleCount;

  const ScriptTestResult({
    required this.ok,
    required this.message,
    this.elapsed,
    this.sampleCount = 0,
  });
}
