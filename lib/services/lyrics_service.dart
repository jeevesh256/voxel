import 'dart:convert';
import 'package:http/http.dart' as http;

class LyricLine {
  final Duration time;
  final String text;

  LyricLine(this.time, this.text);
}

class LyricsResult {
  final List<LyricLine> syncedLyrics;
  final String plainLyrics;

  LyricsResult({required this.syncedLyrics, required this.plainLyrics});
}

class LyricsService {
  static final Map<String, LyricsResult?> _cache = {};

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
  }) async {
    final cleanTrack = _cleanString(trackName);
    final cleanArtist = artistName.contains('Unknown') ? '' : _cleanString(artistName);

    final cacheKey = '$cleanTrack-$cleanArtist-${duration?.inSeconds}';
    if (_cache.containsKey(cacheKey)) {
      return _cache[cacheKey];
    }

    // 1. Attempt exact GET request first with 8-second timeout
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
      print('Exact lyrics fetch error: $e');
    }

    // 2. Fallback to fuzzy search API if exact match failed or timed out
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
      print('Fuzzy lyrics search error: $e');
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
    final linesList = lrcContent.split('\n');
    final timeRegExp = RegExp(r'\[(\d{2}):(\d{2})\.(\d{2,3})\](.*)');

    for (var line in linesList) {
      final match = timeRegExp.firstMatch(line);
      if (match != null) {
        try {
          final minutes = int.parse(match.group(1)!);
          final seconds = int.parse(match.group(2)!);
          final millisStr = match.group(3)!;
          // LRC milliseconds can be 2 or 3 digits
          final milliseconds = millisStr.length == 2
              ? int.parse(millisStr) * 10
              : int.parse(millisStr);

          final text = match.group(4)?.trim() ?? '';
          if (text.isNotEmpty) {
            lines.add(LyricLine(
              Duration(
                minutes: minutes,
                seconds: seconds,
                milliseconds: milliseconds,
              ),
              text,
            ));
          }
        } catch (_) {}
      }
    }

    // Ensure they are sorted by time
    lines.sort((a, b) => a.time.compareTo(b.time));
    return lines;
  }
}
