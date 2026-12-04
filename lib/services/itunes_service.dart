import 'dart:convert';
import 'package:http/http.dart' as http;
import 'network_policy.dart';

class ITunesTrack {
  final String trackName;
  final String artistName;
  final String collectionName;
  final String artworkUrl;

  ITunesTrack({
    required this.trackName,
    required this.artistName,
    required this.collectionName,
    required this.artworkUrl,
  });
}

class ITunesArtist {
  final String artistName;
  final String primaryGenre;
  final String artistLinkUrl;
  final int artistId;

  ITunesArtist({
    required this.artistName,
    required this.primaryGenre,
    required this.artistLinkUrl,
    required this.artistId,
  });
}

class ITunesAlbum {
  final String albumName;
  final String artworkUrl;

  ITunesAlbum({
    required this.albumName,
    required this.artworkUrl,
  });
}

class _ArtistCandidateScore {
  final ITunesArtist artist;
  int score = 0;

  _ArtistCandidateScore({required this.artist});
}

class ITunesService {
  static const String _baseUrl = 'https://itunes.apple.com/search';

  Future<List<ITunesTrack>> searchTracks({required String term, int limit = 10}) async {
    if (await NetworkPolicy.isOfflineModeEnabled()) return [];
    final uri = Uri.parse(_baseUrl).replace(queryParameters: {
      'term': term,
      'entity': 'song',
      'limit': '$limit',
    });

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return [];

      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? [];

      return results.map((item) {
        final trackName = item['trackName'] as String? ?? '';
        final artistName = item['artistName'] as String? ?? '';
        final collectionName = item['collectionName'] as String? ?? '';
        final artwork = (item['artworkUrl100'] as String? ?? '').replaceAll('100x100bb', '1000x1000bb');

        return ITunesTrack(
          trackName: trackName,
          artistName: artistName,
          collectionName: collectionName,
          artworkUrl: artwork,
        );
      }).where((t) => t.trackName.isNotEmpty).toList();
    } catch (_) {
      return [];
    }
  }

  Future<ITunesArtist?> searchArtist({required String artistName}) async {
    if (await NetworkPolicy.isOfflineModeEnabled()) return null;
    final uri = Uri.parse(_baseUrl).replace(queryParameters: {
      'term': artistName,
      'entity': 'musicArtist',
      'limit': '1',
    });

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return null;

      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? [];

      if (results.isEmpty) return null;

      final item = results.first as Map<String, dynamic>;
      return ITunesArtist(
        artistName: item['artistName'] as String? ?? '',
        primaryGenre: item['primaryGenreName'] as String? ?? '',
        artistLinkUrl: item['artistLinkUrl'] as String? ?? '',
        artistId: item['artistId'] as int? ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  /// Disambiguates artists with the same name by cross-referencing the
  /// user's library [trackTitles] and [albumNames] against iTunes track and
  /// album results.
  Future<ITunesArtist?> resolveArtistForLibrary({
    required String artistName,
    List<String> trackTitles = const [],
    List<String> albumNames = const [],
  }) async {
    if (await NetworkPolicy.isOfflineModeEnabled()) return null;

    final targetArtist = _normalizeForMatch(artistName);
    final normalizedTracks = trackTitles
        .map(_normalizeForMatch)
        .where((s) => s.isNotEmpty)
        .toSet();
    final normalizedAlbums = albumNames
        .map(_normalizeForMatch)
        .where((s) => s.isNotEmpty && s != 'unknown album')
        .toSet();

    // 1. Query iTunes songs using artist + sample track/album to find exact artistId
    final queryTerms = <String>[];
    for (final album in albumNames.take(2)) {
      if (album.trim().isNotEmpty &&
          album.trim().toLowerCase() != 'unknown album') {
        queryTerms.add('$artistName $album');
      }
    }
    for (final title in trackTitles.take(3)) {
      if (title.trim().isNotEmpty) {
        queryTerms.add('$artistName $title');
      }
    }

    final Map<int, _ArtistCandidateScore> candidates = {};

    for (final term in queryTerms.take(3)) {
      try {
        final uri = Uri.parse(_baseUrl).replace(queryParameters: {
          'term': term,
          'entity': 'song',
          'limit': '10',
        });
        final resp = await http.get(uri).timeout(const Duration(seconds: 5));
        if (resp.statusCode != 200) continue;

        final decoded = json.decode(resp.body) as Map<String, dynamic>;
        final results = decoded['results'] as List<dynamic>? ?? [];
        for (final raw in results) {
          final item = raw as Map<String, dynamic>;
          final id = item['artistId'] as int? ?? 0;
          final name = item['artistName'] as String? ?? '';
          if (id == 0 || name.isEmpty) continue;

          final normName = _normalizeForMatch(name);
          final artistExact = normName == targetArtist;
          final artistContains =
              normName.contains(targetArtist) || targetArtist.contains(normName);
          if (!artistExact && !artistContains) continue;

          final trackNorm =
              _normalizeForMatch(item['trackName'] as String? ?? '');
          final albumNorm =
              _normalizeForMatch(item['collectionName'] as String? ?? '');

          int score = artistExact ? 10 : 3;
          if (normalizedTracks.any(
              (t) => trackNorm == t || trackNorm.contains(t) || t.contains(trackNorm))) {
            score += 20;
          }
          if (normalizedAlbums.any(
              (a) => albumNorm == a || albumNorm.contains(a) || a.contains(albumNorm))) {
            score += 25;
          }

          final entry = candidates.putIfAbsent(
            id,
            () => _ArtistCandidateScore(
              artist: ITunesArtist(
                artistName: name,
                primaryGenre: item['primaryGenreName'] as String? ?? '',
                artistLinkUrl: item['artistViewUrl'] as String? ?? '',
                artistId: id,
              ),
            ),
          );
          entry.score += score;
        }
      } catch (_) {}
    }

    if (candidates.isNotEmpty) {
      final best = candidates.values.reduce((a, b) => a.score >= b.score ? a : b);
      if (best.score >= 25) {
        return best.artist;
      }
    }

    // 2. Fallback: fetch top musicArtist candidates and verify via their albums
    final artistCandidates = await searchArtists(term: artistName, limit: 6);
    if (artistCandidates.isEmpty) return null;

    if (normalizedAlbums.isEmpty) {
      // No album info to disambiguate; pick best name match
      return artistCandidates.firstWhere(
        (a) => _normalizeForMatch(a.artistName) == targetArtist,
        orElse: () => artistCandidates.first,
      );
    }

    ITunesArtist? bestArtist;
    int bestScore = -1;
    for (final candidate in artistCandidates.take(4)) {
      if (candidate.artistId == 0) continue;
      final normName = _normalizeForMatch(candidate.artistName);
      int score = normName == targetArtist ? 10 : 0;

      final albums = await getArtistAlbumArtworks(
        artistId: candidate.artistId,
        limit: 15,
      );
      for (final album in albums) {
        final aNorm = _normalizeForMatch(album.albumName);
        if (normalizedAlbums
            .any((libA) => aNorm == libA || aNorm.contains(libA) || libA.contains(aNorm))) {
          score += 25;
        }
      }
      if (score > bestScore) {
        bestScore = score;
        bestArtist = candidate;
      }
    }

    return bestArtist ?? artistCandidates.first;
  }

  static String _normalizeForMatch(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'\s*\([^)]*\)|\s*\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<List<ITunesArtist>> searchArtists({required String term, int limit = 5}) async {
    if (await NetworkPolicy.isOfflineModeEnabled()) return [];
    final uri = Uri.parse(_baseUrl).replace(queryParameters: {
      'term': term,
      'entity': 'musicArtist',
      'limit': '$limit',
    });

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return [];

      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? [];

      return results
          .map((item) => ITunesArtist(
                artistName: item['artistName'] as String? ?? '',
                primaryGenre: item['primaryGenreName'] as String? ?? '',
                artistLinkUrl: item['artistLinkUrl'] as String? ?? '',
                artistId: item['artistId'] as int? ?? 0,
              ))
          .where((a) => a.artistName.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<ITunesAlbum>> getArtistAlbumArtworks({required int artistId, int limit = 10}) async {
    if (await NetworkPolicy.isOfflineModeEnabled()) return [];
    final uri = Uri.parse('https://itunes.apple.com/lookup').replace(queryParameters: {
      'id': '$artistId',
      'entity': 'album',
      'limit': '$limit',
    });

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return [];

      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? [];

      // Skip first result (artist info) and get albums
      final albums = results.skip(1).toList();

      return albums
          .map((item) {
            final albumName = item['collectionName'] as String? ?? '';
            final artwork = (item['artworkUrl100'] as String? ?? '')
                .replaceAll('100x100bb', '600x600bb');
            return ITunesAlbum(
              albumName: albumName,
              artworkUrl: artwork,
            );
          })
          .where((album) => album.artworkUrl.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }
}
