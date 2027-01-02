import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LyricLine {
  final Duration time;
  final String text;

  LyricLine(this.time, this.text);
}

class LyricsResult {
  final List<LyricLine> syncedLyrics;
  final String plainLyrics;
  final bool isCustom;

  LyricsResult({
    required this.syncedLyrics,
    required this.plainLyrics,
    this.isCustom = false,
  });
}

class LyricsService {
  static const String _customLyricsPrefsKey = 'custom_lyrics_files_v1';
  static final Map<String, LyricsResult?> _cache = {};
  static Map<String, String>? _customLyricsMap;

  /// Incremented whenever a custom lyrics file is imported or removed so open
  /// lyrics views reload immediately.
  static final ValueNotifier<int> customLyricsVersion = ValueNotifier<int>(0);

  static Future<Map<String, String>> _loadCustomMap() async {
    if (_customLyricsMap != null) return _customLyricsMap!;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_customLyricsPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        _customLyricsMap = {
          for (final e in decoded.entries)
            if (e.value is String && (e.value as String).isNotEmpty)
              e.key: e.value as String,
        };
        return _customLyricsMap!;
      }
    } catch (_) {}
    _customLyricsMap = {};
    return _customLyricsMap!;
  }

  static Future<void> _saveCustomMap() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _customLyricsPrefsKey,
        jsonEncode(_customLyricsMap ?? {}),
      );
    } catch (_) {}
  }

  static Future<bool> hasCustomLyrics(String trackId) async {
    if (trackId.isEmpty) return false;
    final map = await _loadCustomMap();
    final path = map[trackId];
    if (path == null || path.isEmpty) return false;
    return File(path).exists();
  }

  /// Copies a user-selected `.lrc` or `.txt` file into app storage and links
  /// it to [trackId]. Returns `true` if successfully imported.
  static Future<bool> setCustomLyricsFile(
    String trackId,
    String sourceFilePath,
  ) async {
    if (trackId.isEmpty || sourceFilePath.isEmpty) return false;
    final sourceFile = File(sourceFilePath);
    if (!await sourceFile.exists()) return false;

    final docsDir = await getApplicationDocumentsDirectory();
    final lyricsDir = Directory('${docsDir.path}/custom_lyrics');
    if (!await lyricsDir.exists()) {
      await lyricsDir.create(recursive: true);
    }

    final lower = sourceFilePath.toLowerCase();
    final ext = lower.endsWith('.lrc') ? 'lrc' : 'txt';
    final safeKey = trackId.hashCode.abs().toString();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final destPath = '${lyricsDir.path}/lyrics_${safeKey}_$ts.$ext';

    final bytes = await sourceFile.readAsBytes();
    final rawContent = utf8.decode(bytes, allowMalformed: true);
    final content = rawContent.startsWith('\uFEFF')
        ? rawContent.substring(1)
        : rawContent;
    if (content.trim().isEmpty) return false;
    await File(destPath).writeAsString(content);

    final map = await _loadCustomMap();
    final oldPath = map[trackId];
    map[trackId] = destPath;
    await _saveCustomMap();

    if (oldPath != null && oldPath != destPath) {
      try {
        final oldFile = File(oldPath);
        if (await oldFile.exists()) await oldFile.delete();
      } catch (_) {}
    }

    _cache.clear();
    customLyricsVersion.value++;
    return true;
  }

  static Future<void> removeCustomLyricsFile(String trackId) async {
    if (trackId.isEmpty) return;
    final map = await _loadCustomMap();
    final oldPath = map.remove(trackId);
    await _saveCustomMap();
    if (oldPath != null) {
      try {
        final oldFile = File(oldPath);
        if (await oldFile.exists()) await oldFile.delete();
      } catch (_) {}
    }
    _cache.clear();
    customLyricsVersion.value++;
  }

  static LyricsResult? parseLyricsText(String raw, {bool isCustom = false}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final synced = _parseLrc(trimmed);
    if (synced.isNotEmpty) {
      // Strip timestamp tags for the plain fallback view.
      final plain = trimmed
          .split('\n')
          .map((l) => l.replaceAll(RegExp(r'\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]'), '').trim())
          .where((l) => l.isNotEmpty && !RegExp(r'^\[[a-zA-Z]+:.*\]$').hasMatch(l))
          .join('\n');
      return LyricsResult(
        syncedLyrics: synced,
        plainLyrics: plain,
        isCustom: isCustom,
      );
    }
    return LyricsResult(
      syncedLyrics: [],
      plainLyrics: trimmed,
      isCustom: isCustom,
    );
  }

  static Future<LyricsResult?> _loadSidecarLyrics(String filePath) async {
    if (filePath.isEmpty ||
        filePath.startsWith('http://') ||
        filePath.startsWith('https://')) {
      return null;
    }
    final dotIdx = filePath.lastIndexOf('.');
    final base = dotIdx > 0 ? filePath.substring(0, dotIdx) : filePath;
    for (final ext in const ['.lrc', '.LRC', '.txt', '.TXT']) {
      try {
        final candidate = File('$base$ext');
        if (await candidate.exists()) {
          final content = await candidate.readAsString();
          final parsed = parseLyricsText(content, isCustom: true);
          if (parsed != null) return parsed;
        }
      } catch (_) {}
    }
    return null;
  }

  static String _cleanString(String str) {
    return str
        .replaceAll(RegExp(r'\.(mp3|m4a|wav|flac|aac|ogg)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(feat\.[^)]+\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[feat\.[^\]]+\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(official video\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\(official audio\)', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[official video\]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\[official audio\]', caseSensitive: false), '')
        .trim();
  }

  static Future<LyricsResult?> fetchLyrics({
    required String trackName,
    required String artistName,
    String? albumName,
    Duration? duration,
    String? filePath,
  }) async {
    // 1. User-imported custom lyrics file (highest priority)
    if (filePath != null && filePath.isNotEmpty) {
      try {
        final map = await _loadCustomMap();
        final customPath = map[filePath];
        if (customPath != null && customPath.isNotEmpty) {
          final f = File(customPath);
          if (await f.exists()) {
            final content = await f.readAsString();
            final parsed = parseLyricsText(content, isCustom: true);
            if (parsed != null) return parsed;
          }
        }
      } catch (_) {}

      // 2. Sidecar .lrc / .txt file next to the local audio file
      final sidecar = await _loadSidecarLyrics(filePath);
      if (sidecar != null) return sidecar;
    }

    final cleanTrack = _cleanString(trackName);
    final cleanArtist = artistName.contains('Unknown') ? '' : _cleanString(artistName);

    final cacheKey = '$cleanTrack-$cleanArtist-${duration?.inSeconds}';
    if (_cache.containsKey(cacheKey)) {
      return _cache[cacheKey];
    }

    // 3. Attempt exact LRCLIB GET request first with 8-second timeout
    try {
      final uri = Uri.https('lrclib.net', '/api/get', {
        'track_name': cleanTrack,
        if (cleanArtist.isNotEmpty) 'artist_name': cleanArtist,
        if (albumName != null && albumName.isNotEmpty) 'album_name': albumName,
        if (duration != null && duration.inSeconds > 0) 'duration': duration.inSeconds.toString(),
      });

      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final result = _parseData(data);
        if (result != null) {
          _cache[cacheKey] = result;
          return result;
        }
      }
    } catch (e) {
      debugPrint('Exact lyrics fetch error: $e');
    }

    // 4. Fallback to fuzzy search API if exact match failed or timed out
    try {
      final query = cleanArtist.isNotEmpty ? '$cleanTrack $cleanArtist' : cleanTrack;
      final searchUri = Uri.https('lrclib.net', '/api/search', {'q': query});

      final response = await http.get(searchUri).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final List<dynamic> resultsList = jsonDecode(response.body);
        for (var item in resultsList) {
          final result = _parseData(item);
          if (result != null) {
            _cache[cacheKey] = result;
            return result;
          }
        }
      }
    } catch (e) {
      debugPrint('Fuzzy lyrics search error: $e');
    }

    _cache[cacheKey] = null;
    return null;
  }

  static LyricsResult? _parseData(dynamic data) {
    if (data == null || data is! Map) return null;
    final syncedStr = data['syncedLyrics'] as String?;
    final plainStr = data['plainLyrics'] as String?;

    if (syncedStr != null && syncedStr.trim().isNotEmpty) {
      final syncedLines = _parseLrc(syncedStr);
      if (syncedLines.isNotEmpty) {
        return LyricsResult(
          syncedLyrics: syncedLines,
          plainLyrics: plainStr ?? '',
        );
      }
    }

    if (plainStr != null && plainStr.trim().isNotEmpty) {
      return LyricsResult(
        syncedLyrics: [],
        plainLyrics: plainStr,
      );
    }
    return null;
  }

  static List<LyricLine> _parseLrc(String lrcContent) {
    final List<LyricLine> lines = [];
    final timeRegExp = RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');

    for (final rawLine in lrcContent.split('\n')) {
      final matches = timeRegExp.allMatches(rawLine).toList();
      if (matches.isEmpty) continue;
      final text = rawLine.replaceAll(timeRegExp, '').trim();
      if (text.isEmpty) continue;
      for (final match in matches) {
        try {
          final minutes = int.parse(match.group(1)!);
          final seconds = int.parse(match.group(2)!);
          final millisStr = match.group(3) ?? '0';
          final milliseconds = millisStr.length == 1
              ? int.parse(millisStr) * 100
              : millisStr.length == 2
                  ? int.parse(millisStr) * 10
                  : int.parse(millisStr);
          lines.add(LyricLine(
            Duration(
              minutes: minutes,
              seconds: seconds,
              milliseconds: milliseconds,
            ),
            text,
          ));
        } catch (_) {}
      }
    }

    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }
}
