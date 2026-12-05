import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/song.dart';
import 'audio_tag_writer.dart';
import 'dart:io';

class SongMetadataCache {
  /// Incremented whenever artist or song artwork is updated on disk so
  /// listeners (like LibraryPage) refresh immediately.
  final ValueNotifier<int> artworkVersion = ValueNotifier<int>(0);

  void notifyArtworkUpdated([String? filePath]) {
    if (filePath != null && filePath.isNotEmpty) {
      final file = File(filePath);
      FileImage(file).evict();
      ResizeImage(FileImage(file), width: 168, height: 168).evict();
      ResizeImage(FileImage(file), width: 150, height: 150).evict();
    }
    artworkVersion.value++;
  }
    /// Remove cached metadata for a song (revert to original)
    Future<void> removeMetadata(String filePath) async {
      _cache.remove(filePath);
      await _saveCache();
    }
  // Singleton so all callers share the same in-memory cache
  static final SongMetadataCache _instance = SongMetadataCache._internal();
  factory SongMetadataCache() => _instance;
  SongMetadataCache._internal();

  static const String _cacheKey = 'song_metadata_cache';
  late SharedPreferences _prefs;
  bool _initialized = false;
  final Map<String, Map<String, dynamic>> _cache = {};

  Future<void> initialize() async {
    if (_initialized) return;
    _prefs = await SharedPreferences.getInstance();
    await _loadCache();
    _initialized = true;
  }

  /// Reads embedded ID3/FLAC/M4A/OGG tags from disk for any [files] not yet
  /// present in [_cache], e.g. after clearing app storage.
  Future<int> hydrateMissingFromFiles(List<File> files) async {
    await initialize();
    final missingPaths = files
        .map((f) => f.path)
        .where((p) => p.isNotEmpty && !_cache.containsKey(p))
        .toList();
    if (missingPaths.isEmpty) return 0;

    final dir = await getApplicationDocumentsDirectory();
    final artDir = '${dir.path}/embedded_art';
    final tagsList = await AudioTagWriter.readTagsBatch(missingPaths, artDir);
    if (tagsList.isEmpty) return 0;

    int count = 0;
    bool updatedArt = false;
    for (final entry in tagsList) {
      final path = entry['filePath'] as String? ?? '';
      if (path.isEmpty) continue;
      final title = (entry['title'] as String? ?? '').trim();
      final artist = (entry['artist'] as String? ?? '').trim();
      final album = (entry['album'] as String? ?? '').trim();
      final albumArt = (entry['albumArt'] as String? ?? '').trim();
      final durationMs = (entry['durationMs'] as num?)?.toInt() ?? 0;

      if (title.isEmpty &&
          artist.isEmpty &&
          album.isEmpty &&
          albumArt.isEmpty &&
          durationMs <= 0) {
        continue;
      }

      final fallback = Song.fromFile(File(path));
      _cache[path] = {
        'title': title.isNotEmpty ? title : fallback.title,
        'artist': artist.isNotEmpty ? artist : fallback.artist,
        'album': album,
        'albumArt': albumArt,
        'duration': durationMs,
      };
      if (albumArt.isNotEmpty) updatedArt = true;
      count++;
    }
    if (count > 0) {
      await _saveCache();
      notifyArtworkUpdated();
    }
    return count;
  }

  Future<void> _loadCache() async {
    final cacheJson = _prefs.getString(_cacheKey);
    if (cacheJson != null) {
      try {
        final decoded = jsonDecode(cacheJson) as Map<String, dynamic>;
        _cache.clear();
        _cache.addAll(decoded.cast<String, Map<String, dynamic>>());
      } catch (e) {
        print('Error loading metadata cache: $e');
      }
    }
  }

  Future<void> _saveCache() async {
    try {
      final encoded = jsonEncode(_cache);
      await _prefs.setString(_cacheKey, encoded);
    } catch (e) {
      print('Error saving metadata cache: $e');
    }
  }

  /// Save metadata for a song (and write tags to the local audio file).
  Future<bool> saveMetadata(Song song, {bool writeToFile = true}) async {
    _cache[song.filePath] = {
      'title': song.title,
      'artist': song.artist,
      'album': song.album,
      'albumArt': song.albumArt,
      'duration': song.duration.inMilliseconds,
    };
    await _saveCache();
    if (!writeToFile) return false;
    return AudioTagWriter.writeTags(
      filePath: song.filePath,
      title: song.title,
      artist: song.artist,
      album: song.album,
      artworkPath: song.albumArt,
    );
  }

  /// Get cached metadata for a file path
  Map<String, dynamic>? getMetadata(String filePath) {
    return _cache[filePath];
  }

  /// Create a Song from file with cached metadata if available
  Song createSongFromFile(File file) {
    final cached = getMetadata(file.path);

    if (cached != null) {
      return Song(
        id: file.path,
        filePath: file.path,
        title: cached['title'] ?? Song.fromFile(file).title,
        artist: cached['artist'] ?? 'Unknown Artist',
        album: cached['album'] ?? '',
        albumArt: cached['albumArt'] ?? '',
        duration: Duration(milliseconds: cached['duration'] ?? 0),
      );
    }

    // No cached metadata, return Song from File with Duration.zero to prevent 3-minute overrides
    return Song.fromFile(file);
  }

  /// Clear all cached metadata
  Future<void> clearCache() async {
    _cache.clear();
    await _saveCache();
  }
}
