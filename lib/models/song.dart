import 'dart:io';

class Song {
  final String id;
  final String filePath;
  final String title;
  final String artist;
  final String album;
  final String albumArt;
  final Duration duration;

  const Song({
    required this.id,
    required this.filePath,
    required this.title,
    required this.artist,
    this.album = '',
    this.albumArt = '',
    this.duration = Duration.zero,
  });

  static final RegExp _extRegex =
      RegExp(r'\.(mp3|m4a|wav|aac|flac|ogg|opus|webm)$', caseSensitive: false);

  static final RegExp _bracketedYtSuffixRegex = RegExp(
    r'\s*[\(\[]\s*(?:'
    r'(?:official\s+)?(?:music\s+|lyric(?:s)?\s+|audio\s+|video\s+|live\s+)*(?:music\s+video|lyric\s+video|lyrics?|official\s+audio|official\s+video|visualizer|audio|video|mv|m/v|hd|4k|hq|official)'
    r'|with\s+lyrics?'
    r')\s*[\)\]]',
    caseSensitive: false,
  );

  static final RegExp _trailingYtSuffixRegex = RegExp(
    r'(?:\s*[-|•–—]\s*|\s+)'
    r'(?:official\s+(?:music\s+|lyric(?:s)?\s+)?(?:video|audio|visualizer)|(?:music|lyric)\s+video|with\s+lyrics?)'
    r'\s*$',
    caseSensitive: false,
  );

  /// Cleans common YouTube download suffixes (e.g. `(Official Music Video)`,
  /// `[Lyrics]`, `- Official Audio`) from [raw] while preserving the title if
  /// the song itself is named something like `"Official Music Video"`.
  static String cleanTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;

    var cleaned = trimmed.replaceAll(_bracketedYtSuffixRegex, ' ');
    cleaned = cleaned.replaceAll(_trailingYtSuffixRegex, '');
    cleaned = cleaned
        .replaceAll(RegExp(r'\s*[-|•–—]\s*$'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    return cleaned.isEmpty ? trimmed : cleaned;
  }

  factory Song.fromFile(File file) {
    final rawName = file.path.split('/').last.replaceAll(_extRegex, '');
    return Song(
      id: file.path,
      filePath: file.path,
      title: cleanTitle(rawName),
      artist: 'Unknown Artist',
      album: '',
    );
  }

  Song copyWith({
    String? id,
    String? filePath,
    String? title,
    String? artist,
    String? album,
    String? albumArt,
    Duration? duration,
  }) {
    return Song(
      id: id ?? this.id,
      filePath: filePath ?? this.filePath,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      albumArt: albumArt ?? this.albumArt,
      duration: duration ?? this.duration,
    );
  }
}
