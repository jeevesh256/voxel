import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import '../models/song.dart';
import '../utils/artist_utils.dart';
import 'itunes_service.dart';

class MetadataResult {
  final String title;
  final String artist;
  final String album;
  final String? albumArtPath;
  final String? releaseId;
  final String? coverArtUrl;
  final Duration? duration;
  final bool isFromFile;
  final bool isFromAPI;
  final String? source;

  MetadataResult({
    required this.title,
    required this.artist,
    required this.album,
    this.albumArtPath,
    this.releaseId,
    this.coverArtUrl,
    this.duration,
    this.isFromFile = false,
    this.isFromAPI = false,
    this.source,
  });
}

class MetadataService {
  final ITunesService _iTunesService = ITunesService();

  /// Extract basic metadata from filename
  MetadataResult extractFilenameMetadata(String filePath) {
    // Extract filename without extension
    String filename = filePath
        .split('/')
        .last
        .replaceAll(RegExp(r'\.(mp3|m4a|wav|aac|flac)$'), '');

    // Try to parse common patterns like "Artist - Title" or "Title"
    String title = filename;
    String artist = 'Unknown Artist';

    // Check for "Artist - Title" pattern
    if (filename.contains(' - ')) {
      final parts = filename.split(' - ');
      if (parts.length >= 2) {
        artist = parts[0].trim();
        title = parts.sublist(1).join(' - ').trim();
      }
    }

    // Remove trailing (feat. ...) and [ ... ] from title
    title = title.replaceAll(RegExp(r'\s*\(feat\..*?\)', caseSensitive: false), '').trim();
    title = title.replaceAll(RegExp(r'\s*\[.*?\]'), '').trim();

    // Remove trailing (feat. ...) and [ ... ] from artist
    artist = artist.replaceAll(RegExp(r'\s*\(feat\..*?\)', caseSensitive: false), '').trim();
    artist = artist.replaceAll(RegExp(r'\s*\[.*?\]'), '').trim();

    // Remove trailing unmatched parenthesis or brackets from artist
    artist = artist.replaceAll(RegExp(r'[\[\(][^\]\)]*$'), '').trim();

    return MetadataResult(
      title: title,
      artist: artist,
      album: '',
      isFromFile: true,
      source: 'File',
    );
  }

  String _stripFeatAndBrackets(String input) {
    return input
        .replaceAll(RegExp(r'\s*[\(\[](?:feat\.?|ft\.?)\s+[^\)\]]*[\)\]]', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s*\[[^\]]*\]'), '')
        .trim();
  }

  String _norm(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Enrich metadata using iTunes API, scoring candidates accurately across
  /// primary and featured artists instead of blindly picking tracks.first.
  Future<MetadataResult?> enrichMetadata({
    required String title,
    String? artist,
    int limit = 10,
  }) async {
    try {
      final cleanTitle = Song.cleanTitle(title);
      final baseTitle = _stripFeatAndBrackets(cleanTitle);
      final artistTokens = artist != null && artist.trim().isNotEmpty
          ? ArtistUtils.splitArtists(artist)
          : <String>[];
      final primaryArtist =
          artistTokens.isNotEmpty ? artistTokens.first : (artist ?? '').trim();

      final query = [primaryArtist, baseTitle.isNotEmpty ? baseTitle : cleanTitle]
          .where((e) => e.trim().isNotEmpty)
          .join(' ')
          .trim();
      final tracks = await _iTunesService.searchTracks(
        term: query.isNotEmpty ? query : cleanTitle,
        limit: limit,
      );

      if (tracks.isEmpty) {
        return null;
      }

      final targetTitleFull = _norm(cleanTitle);
      final targetTitleBase = _norm(baseTitle);
      final targetArtists = artistTokens.map(_norm).where((s) => s.isNotEmpty).toList();

      ITunesTrack bestMatch = tracks.first;
      int bestScore = -1;

      for (final track in tracks) {
        int score = 0;
        final tFull = _norm(track.trackName);
        final tBase = _norm(_stripFeatAndBrackets(track.trackName));
        if (tFull == targetTitleFull || tBase == targetTitleBase) {
          score += 30;
        } else if (targetTitleBase.length >= 3 &&
            (tBase.contains(targetTitleBase) || targetTitleBase.contains(tBase))) {
          score += 15;
        }

        if (targetArtists.isNotEmpty) {
          final trackArtists = ArtistUtils.splitArtists(track.artistName)
              .map(_norm)
              .where((s) => s.isNotEmpty)
              .toList();
          final trackFullNorm = _norm(track.artistName);
          int matchedArtists = 0;
          for (final ta in targetArtists) {
            if (trackArtists.any((a) => a == ta || a.contains(ta) || ta.contains(a)) ||
                trackFullNorm.contains(ta)) {
              matchedArtists++;
            }
          }
          score += matchedArtists * 20;
        }

        if (score > bestScore) {
          bestScore = score;
          bestMatch = track;
        }
      }

      if (bestScore < 15) {
        return null;
      }

      String? albumArtPath;

      if (bestMatch.artworkUrl.isNotEmpty) {
        albumArtPath = await downloadCoverArtFromUrl(
          url: bestMatch.artworkUrl,
          identifier: '${bestMatch.artistName}_${bestMatch.collectionName}',
        );
      }

      return MetadataResult(
        title: bestMatch.trackName,
        artist: bestMatch.artistName,
        album: bestMatch.collectionName,
        albumArtPath: albumArtPath,
        coverArtUrl: bestMatch.artworkUrl,
        isFromAPI: true,
        source: 'iTunes',
      );
    } catch (e) {
      print('Error enriching metadata: $e');
      return null;
    }
  }

  /// Update metadata for a song: use existing tags or filename, then enrich from iTunes
  Future<Song> updateSongMetadata(Song song) async {
    print('Starting metadata update for: ${song.filePath}');

    final fileMetadata = extractFilenameMetadata(song.filePath);
    final effectiveTitle =
        song.title.trim().isNotEmpty ? song.title.trim() : fileMetadata.title;
    final effectiveArtist = (song.artist.trim().isNotEmpty &&
            song.artist.trim().toLowerCase() != 'unknown artist')
        ? song.artist.trim()
        : fileMetadata.artist;

    final apiMetadata = await enrichMetadata(
      title: effectiveTitle,
      artist: effectiveArtist != 'Unknown Artist' ? effectiveArtist : null,
    );

    if (apiMetadata != null) {
      print('Using API metadata');
      // Use API metadata
      return song.copyWith(
        title: apiMetadata.title,
        artist: apiMetadata.artist,
        album: apiMetadata.album,
        albumArt: apiMetadata.albumArtPath ?? song.albumArt,
      );
    }

    print('No API match, using filename parsing');
    // No API match, use filename parsing
    return song.copyWith(
      title: fileMetadata.title,
      artist: fileMetadata.artist,
      album: fileMetadata.album,
    );
  }

  /// Fetch multiple candidate metadata results from the API (no downloads yet)
  Future<List<MetadataResult>> searchMetadataOptions({
    required String title,
    String? artist,
    int limit = 10,
  }) async {
    final lowerArtist = artist?.trim().toLowerCase() ?? '';
    final isGenericArtist = lowerArtist == 'unknown artist' ||
        lowerArtist == 'untitled artist' ||
        lowerArtist == 'unknown' ||
        lowerArtist == 'untitled' ||
        lowerArtist == 'unknown_artist' ||
        lowerArtist == 'untitled_artist';
    final cleanArtist = isGenericArtist ? null : artist;

    try {
      final query = [cleanArtist, title]
          .whereType<String>()
          .where((e) => e.trim().isNotEmpty)
          .join(' ')
          .trim();
      final iTunesTracks = await _iTunesService.searchTracks(
        term: query.isNotEmpty ? query : title,
        limit: limit,
      );
      final iTunesResults = iTunesTracks.map((t) {
        return MetadataResult(
          title: t.trackName,
          artist: t.artistName,
          album: t.collectionName,
          coverArtUrl: t.artworkUrl,
          isFromAPI: true,
          source: 'iTunes',
        );
      }).toList();

      // De-duplicate by title+artist.
      final merged = <String, MetadataResult>{};
      for (final r in iTunesResults) {
        final key = '${r.title.toLowerCase()}__${r.artist.toLowerCase()}';
        merged.putIfAbsent(key, () => r);
      }

      return merged.values.take(limit).toList();
    } catch (e) {
      print('Error searching metadata options: $e');
      return [];
    }
  }

  /// Download cover art for a release and persist it; returns saved file path.
  Future<String?> downloadCoverArtForRelease({
    required String releaseId,
    required String identifier,
  }) async {
    // Release-id based artwork lookup is disabled; iTunes flow uses direct URLs.
    return null;
  }

  /// Download cover art from a direct URL and persist it; returns saved file path.
  Future<String?> downloadCoverArtFromUrl({
    required String url,
    required String identifier,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      final uri = Uri.parse(url);
      final response = await http.get(uri).timeout(timeout);
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          response.bodyBytes.isEmpty) {
        return null;
      }
      return await _saveAlbumArtBytes(response.bodyBytes, identifier);
    } catch (e) {
      print('Error downloading cover art from $url: $e');
      return null;
    }
  }

  /// Persist provided album art bytes; returns saved file path or null.
  Future<String?> saveAlbumArtBytes(
      {required List<int> bytes, required String identifier}) async {
    try {
      return await _saveAlbumArtBytes(bytes, identifier);
    } catch (e) {
      print('Error saving provided album art bytes: $e');
      return null;
    }
  }

  /// Save album art from downloaded bytes
  Future<String?> _saveAlbumArtBytes(
      List<int> artData, String identifier) async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final albumArtDir = Directory('${appDir.path}/album_art');

      if (!await albumArtDir.exists()) {
        await albumArtDir.create(recursive: true);
      }

      // Sanitize identifier for filename
      final sanitized = identifier
          .replaceAll(RegExp(r'[^\w\s-]'), '')
          .replaceAll(RegExp(r'\s+'), '_');

      final artFile = File('${albumArtDir.path}/$sanitized.jpg');

      await artFile.writeAsBytes(artData);
      return artFile.path;
    } catch (e) {
      print('Error saving album art: $e');
      return null;
    }
  }
}
