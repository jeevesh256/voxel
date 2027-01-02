import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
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
  static const String _artistDiskCacheKey = 'itunes_artist_disk_cache_v4';
  static const String _albumsDiskCacheKey = 'itunes_albums_disk_cache_v3';

  // In-memory session caches backed by persistent disk cache
  static final Map<String, ITunesArtist?> _artistSessionCache = {};
  static final Map<int, List<ITunesAlbum>> _albumsSessionCache = {};
  static final Map<String, String?> _portraitSessionCache = {};
  static bool _diskCacheLoaded = false;

  /// Loads persisted artist info and album lists into memory for instant
  /// offline access. Safe to call multiple times.
  static Future<void> ensureDiskCacheLoaded() async {
    if (_diskCacheLoaded) return;
    _diskCacheLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final artistJson = prefs.getString(_artistDiskCacheKey);
      if (artistJson != null && artistJson.isNotEmpty) {
        final decoded = json.decode(artistJson) as Map<String, dynamic>;
        decoded.forEach((key, val) {
          if (val is Map<String, dynamic>) {
            _artistSessionCache.putIfAbsent(
              key,
              () => ITunesArtist(
                artistName: (val['n'] ?? val['artistName']) as String? ?? '',
                primaryGenre:
                    (val['g'] ?? val['primaryGenre']) as String? ?? '',
                artistLinkUrl:
                    (val['u'] ?? val['artistLinkUrl']) as String? ?? '',
                artistId: (val['id'] ?? val['artistId']) as int? ?? 0,
              ),
            );
          }
        });
      }
      final albumsJson = prefs.getString(_albumsDiskCacheKey);
      if (albumsJson != null && albumsJson.isNotEmpty) {
        final decoded = json.decode(albumsJson) as Map<String, dynamic>;
        decoded.forEach((key, val) {
          final id = int.tryParse(key);
          if (id != null && val is List<dynamic>) {
            _albumsSessionCache.putIfAbsent(
              id,
              () => val
                  .whereType<Map<String, dynamic>>()
                  .map((a) => ITunesAlbum(
                        albumName:
                            (a['a'] ?? a['albumName']) as String? ?? '',
                        artworkUrl:
                            (a['w'] ?? a['artworkUrl']) as String? ?? '',
                      ))
                  .toList(),
            );
          }
        });
      }
    } catch (_) {}
  }

  static Future<void>? _pendingPersist;

  static void _schedulePersistDiskCache() {
    _pendingPersist ??= Future.delayed(const Duration(milliseconds: 600), () async {
      _pendingPersist = null;
      await _persistDiskCache();
    });
  }

  static Future<void> _persistDiskCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final artistMap = <String, dynamic>{};
      _artistSessionCache.forEach((key, val) {
        if (val != null && val.artistId != 0) {
          artistMap[key] = {
            'n': val.artistName,
            'g': val.primaryGenre,
            'u': val.artistLinkUrl,
            'id': val.artistId,
          };
        }
      });
      final albumsMap = <String, dynamic>{};
      _albumsSessionCache.forEach((id, list) {
        if (list.isNotEmpty) {
          albumsMap['$id'] = list
              .take(8)
              .map((a) => {
                    'a': a.albumName,
                    'w': a.artworkUrl,
                  })
              .toList();
        }
      });
      await prefs.setString(_artistDiskCacheKey, json.encode(artistMap));
      await prefs.setString(_albumsDiskCacheKey, json.encode(albumsMap));
    } catch (_) {}
  }

  ITunesArtist? getCachedArtistSync(String artistName) =>
      _artistSessionCache[artistName.trim().toLowerCase()];

  List<ITunesAlbum>? getCachedAlbumsSync(int artistId) =>
      _albumsSessionCache[artistId];

  void setCachedArtistOverride(String artistName, ITunesArtist artist) {
    final key = artistName.trim().toLowerCase();
    _artistSessionCache[key] = artist;
    _schedulePersistDiskCache();
  }

  void clearCachedArtist(String artistName) {
    final key = artistName.trim().toLowerCase();
    final existing = _artistSessionCache.remove(key);
    if (existing != null) {
      _albumsSessionCache.remove(existing.artistId);
    }
    _schedulePersistDiskCache();
  }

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
  /// user's library [trackTitles], [albumNames], and [rawArtistCredits]
  /// against iTunes track, album, and genre results.
  Future<ITunesArtist?> resolveArtistForLibrary({
    required String artistName,
    List<String> trackTitles = const [],
    List<String> albumNames = const [],
    List<String> rawArtistCredits = const [],
  }) async {
    await ensureDiskCacheLoaded();
    final cacheKey = artistName.trim().toLowerCase();
    if (_artistSessionCache.containsKey(cacheKey)) {
      return _artistSessionCache[cacheKey];
    }
    if (await NetworkPolicy.isOfflineModeEnabled()) return null;

    final targetArtist = _normalizeForMatch(artistName);
    final normalizedTracks = trackTitles
        .map(_normalizeForMatch)
        .where((s) => s.isNotEmpty)
        .toSet();
    final normalizedAlbums = albumNames
        .map(_normalizeAlbumForMatch)
        .where((s) => s.isNotEmpty && s != 'unknown album')
        .toSet();

    final queryTerms = <String>[];
    for (final rawCredit in rawArtistCredits.take(1)) {
      if (rawCredit.trim().isNotEmpty && trackTitles.isNotEmpty) {
        queryTerms.add('$rawCredit ${trackTitles.first}');
      }
    }
    for (final album in albumNames.take(1)) {
      if (album.trim().isNotEmpty &&
          album.trim().toLowerCase() != 'unknown album') {
        queryTerms.add('$artistName $album');
      }
    }
    for (final title in trackTitles.take(2)) {
      if (title.trim().isNotEmpty) {
        queryTerms.add('$artistName $title');
      }
    }

    final Map<int, _ArtistCandidateScore> candidates = {};
    final Set<String> inferredGenres = {};

    // Run song queries + musicArtist search in parallel for minimal latency
    final songFutures = queryTerms.take(3).map((term) async {
      try {
        final uri = Uri.parse(_baseUrl).replace(queryParameters: {
          'term': term,
          'entity': 'song',
          'limit': '10',
        });
        final resp = await http.get(uri).timeout(const Duration(seconds: 3));
        if (resp.statusCode != 200) return <dynamic>[];
        final decoded = json.decode(resp.body) as Map<String, dynamic>;
        return decoded['results'] as List<dynamic>? ?? [];
      } catch (_) {
        return <dynamic>[];
      }
    }).toList();

    final artistSearchFuture = searchArtists(term: artistName, limit: 20);
    final songResponses = await Future.wait(songFutures);

    for (final results in songResponses) {
      for (final raw in results) {
        final item = raw as Map<String, dynamic>;
        final id = item['artistId'] as int? ?? 0;
        final name = item['artistName'] as String? ?? '';
        if (id == 0 || name.isEmpty) continue;

        final trackNorm =
            _normalizeForMatch(item['trackName'] as String? ?? '');
        final albumNorm =
            _normalizeForMatch(item['collectionName'] as String? ?? '');
        final genre = (item['primaryGenreName'] as String? ?? '').trim();

        final trackMatches = trackNorm.isNotEmpty &&
            normalizedTracks.any((t) =>
                trackNorm == t ||
                (t.length >= 3 && trackNorm.contains(t)) ||
                (trackNorm.length >= 3 && t.contains(trackNorm)));
        final albumMatches = albumNorm.isNotEmpty &&
            normalizedAlbums.any((a) =>
                albumNorm == a ||
                (a.length >= 3 && albumNorm.contains(a)) ||
                (albumNorm.length >= 3 && a.contains(albumNorm)));

        final normName = _normalizeForMatch(name);
        if (trackMatches &&
            genre.isNotEmpty &&
            (normName == targetArtist || normName.contains(targetArtist))) {
          inferredGenres.add(genre.toLowerCase());
        }

        if (normName != targetArtist) continue;

        int score = 10;
        if (trackMatches) score += 20;
        if (albumMatches) score += 25;

        final entry = candidates.putIfAbsent(
          id,
          () => _ArtistCandidateScore(
            artist: ITunesArtist(
              artistName: name,
              primaryGenre: genre,
              artistLinkUrl: item['artistViewUrl'] as String? ?? '',
              artistId: id,
            ),
          ),
        );
        entry.score += score;
      }
    }

    if (candidates.isNotEmpty) {
      final best = candidates.values.reduce((a, b) => a.score >= b.score ? a : b);
      if (best.score >= 25) {
        _artistSessionCache[cacheKey] = best.artist;
        _schedulePersistDiskCache();
        return best.artist;
      }
    }

    final allCandidates = await artistSearchFuture;
    if (allCandidates.isEmpty) return null;

    final exactCandidates = allCandidates
        .where((a) => _normalizeForMatch(a.artistName) == targetArtist)
        .toList();
    if (exactCandidates.isEmpty) return null;

    if (exactCandidates.length == 1) {
      final only = exactCandidates.first;
      _artistSessionCache[cacheKey] = only;
      _schedulePersistDiskCache();
      return only;
    }

    // Verify top homonym candidates in parallel
    final scored = await Future.wait(exactCandidates.take(5).map((candidate) async {
      if (candidate.artistId == 0) return (candidate, -1);
      int score = 10;

      if (inferredGenres.isNotEmpty && candidate.primaryGenre.isNotEmpty) {
        if (_genresCompatible(inferredGenres, candidate.primaryGenre)) {
          score += 15;
        } else {
          score -= 5;
        }
      }

      final albumsFuture = getArtistAlbumArtworks(
        artistId: candidate.artistId,
        limit: 15,
      );
      final tracksFuture = normalizedTracks.isNotEmpty
          ? () async {
              try {
                final uri = Uri.parse('https://itunes.apple.com/lookup').replace(
                  queryParameters: {
                    'id': '${candidate.artistId}',
                    'entity': 'song',
                    'limit': '25',
                  },
                );
                final resp =
                    await http.get(uri).timeout(const Duration(seconds: 3));
                if (resp.statusCode != 200) return <dynamic>[];
                final decoded = json.decode(resp.body) as Map<String, dynamic>;
                return (decoded['results'] as List<dynamic>? ?? [])
                    .skip(1)
                    .toList();
              } catch (_) {
                return <dynamic>[];
              }
            }()
          : Future.value(<dynamic>[]);

      final albums = await albumsFuture;
      final tracks = await tracksFuture;

      for (final album in albums) {
        final aNorm = _normalizeAlbumForMatch(album.albumName);
        if (aNorm.isNotEmpty &&
            normalizedAlbums.any((libA) =>
                aNorm == libA ||
                (libA.length >= 3 && aNorm.contains(libA)) ||
                (aNorm.length >= 3 && libA.contains(aNorm)))) {
          score += 25;
        }
      }

      for (final raw in tracks) {
        final item = raw as Map<String, dynamic>;
        final tNorm = _normalizeForMatch(item['trackName'] as String? ?? '');
        if (tNorm.isNotEmpty &&
            normalizedTracks.any((t) =>
                tNorm == t ||
                (t.length >= 3 && tNorm.contains(t)) ||
                (tNorm.length >= 3 && t.contains(tNorm)))) {
          score += 20;
        }
      }

      // Prefer candidates with an actual discography over empty/stub entries.
      score += albums.length.clamp(0, 10) * 2;

      return (candidate, score);
    }));

    ITunesArtist? bestArtist;
    int bestScore = -1;
    for (final (candidate, score) in scored) {
      if (score > bestScore) {
        bestScore = score;
        bestArtist = candidate;
      }
    }

    if (bestArtist == null) return null;
    _artistSessionCache[cacheKey] = bestArtist;
    _schedulePersistDiskCache();
    return bestArtist;
  }

  /// Fetches a verified artist portrait URL using Deezer (track contributors
  /// + artist discography) and MusicBrainz/Wikipedia, cross-checked against
  /// [trackTitles], [albumNames], [rawArtistCredits], and [verifiedAlbums].
  /// Returns `null` if no verified portrait is found so the caller can fall
  /// back to the artist's Featured In artwork or the song's own artwork.
  Future<String?> fetchArtistPortraitUrl({
    required String artistName,
    String artistLinkUrl = '',
    List<String> trackTitles = const [],
    List<String> albumNames = const [],
    List<String> rawArtistCredits = const [],
    List<String> verifiedAlbums = const [],
  }) async {
    if (await NetworkPolicy.isOfflineModeEnabled()) return null;

    final cacheKey =
        '${artistName.trim().toLowerCase()}_${verifiedAlbums.take(2).join('_').toLowerCase()}';
    if (_portraitSessionCache.containsKey(cacheKey)) {
      return _portraitSessionCache[cacheKey];
    }

    final combinedAlbums = [...albumNames, ...verifiedAlbums];
    final results = await Future.wait([
      _fetchDeezerArtistPortrait(
        artistName: artistName,
        trackTitles: trackTitles,
        albumNames: combinedAlbums,
        rawArtistCredits: rawArtistCredits,
      ),
      _fetchMusicBrainzWikipediaPortrait(
        artistName: artistName,
        trackTitles: trackTitles,
        albumNames: combinedAlbums,
      ),
    ]);

    final (deezerUrl, deezerScore) = results[0];
    final (mbUrl, mbScore) = results[1];

    String? bestUrl;
    if (deezerUrl != null && deezerUrl.isNotEmpty && deezerScore >= 25) {
      bestUrl = deezerUrl;
    } else if (mbUrl != null && mbUrl.isNotEmpty && mbScore >= 25) {
      bestUrl = mbUrl;
    }

    final compactUrl = bestUrl
        ?.replaceAll('1000x1000', '500x500')
        .replaceAll('600x600', '400x400');
    _portraitSessionCache[cacheKey] = compactUrl;
    return compactUrl;
  }

  Future<(String?, int)> _fetchMusicBrainzWikipediaPortrait({
    required String artistName,
    required List<String> trackTitles,
    required List<String> albumNames,
  }) async {
    final targetArtist = _normalizeForMatch(artistName);
    final normalizedTracks =
        trackTitles.map(_normalizeForMatch).where((s) => s.isNotEmpty).toSet();
    final normalizedAlbums = albumNames
        .map(_normalizeAlbumForMatch)
        .where((s) => s.isNotEmpty && s != 'unknown album')
        .toSet();
    if (normalizedAlbums.isEmpty && normalizedTracks.isEmpty) {
      return (null, 0);
    }

    const mbHeaders = {'User-Agent': 'VoxelMusicPlayer/1.0 (contact@voxel.app)'};
    try {
      final searchUri =
          Uri.parse('https://musicbrainz.org/ws/2/artist').replace(
        queryParameters: {
          'query': 'artist:"$artistName"',
          'fmt': 'json',
          'limit': '5',
        },
      );
      final resp = await http
          .get(searchUri, headers: mbHeaders)
          .timeout(const Duration(seconds: 3));
      if (resp.statusCode != 200) return (null, 0);

      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final artists = decoded['artists'] as List<dynamic>? ?? [];
      final exact = artists
          .where((a) =>
              _normalizeForMatch(
                  (a as Map<String, dynamic>)['name'] as String? ?? '') ==
              targetArtist)
          .take(3)
          .toList();
      if (exact.isEmpty) return (null, 0);

      final checked = await Future.wait(exact.map((raw) async {
        final mbid = (raw as Map<String, dynamic>)['id'] as String? ?? '';
        if (mbid.isEmpty) return (null as String?, 0);
        try {
          final lookupUri =
              Uri.parse('https://musicbrainz.org/ws/2/artist/$mbid').replace(
            queryParameters: {
              'inc': 'release-groups+url-rels',
              'fmt': 'json',
            },
          );
          final lResp = await http
              .get(lookupUri, headers: mbHeaders)
              .timeout(const Duration(seconds: 3));
          if (lResp.statusCode != 200) return (null as String?, 0);

          final lDecoded = json.decode(lResp.body) as Map<String, dynamic>;
          final rgs = lDecoded['release-groups'] as List<dynamic>? ?? [];
          int score = 10;
          for (final rg in rgs) {
            final title = _normalizeAlbumForMatch(
                (rg as Map<String, dynamic>)['title'] as String? ?? '');
            if (title.isEmpty) continue;
            if (normalizedAlbums.any((libA) =>
                title == libA || title.contains(libA) || libA.contains(title))) {
              score += 25;
            }
            if (normalizedTracks.any((t) =>
                title == t || title.contains(t) || t.contains(title))) {
              score += 15;
            }
          }
          if (score < 25) return (null as String?, 0);

          final relations = lDecoded['relations'] as List<dynamic>? ?? [];
          String? wikiTitle;
          for (final rel in relations) {
            final r = rel as Map<String, dynamic>;
            final type = r['type'] as String? ?? '';
            final urlObj = r['url'] as Map<String, dynamic>?;
            final res = urlObj?['resource'] as String? ?? '';
            if (type == 'wikipedia' && res.contains('en.wikipedia.org/wiki/')) {
              wikiTitle = Uri.decodeComponent(
                  res.split('en.wikipedia.org/wiki/').last);
              break;
            }
          }
          if (wikiTitle == null || wikiTitle.isEmpty) {
            return (null as String?, 0);
          }

          final wikiUri =
              Uri.parse('https://en.wikipedia.org/w/api.php').replace(
            queryParameters: {
              'action': 'query',
              'titles': wikiTitle,
              'prop': 'pageimages',
              'pithumbsize': '1000',
              'format': 'json',
            },
          );
          final wResp =
              await http.get(wikiUri).timeout(const Duration(seconds: 3));
          if (wResp.statusCode != 200) return (null as String?, 0);
          final wDecoded = json.decode(wResp.body) as Map<String, dynamic>;
          final pages = (wDecoded['query']
                  as Map<String, dynamic>?)?['pages'] as Map<String, dynamic>? ??
              {};
          for (final page in pages.values) {
            final thumb = ((page as Map<String, dynamic>)['thumbnail']
                    as Map<String, dynamic>?)?['source'] as String? ??
                '';
            if (thumb.isNotEmpty) {
              return (thumb, score);
            }
          }
        } catch (_) {}
        return (null as String?, 0);
      }));

      String? bestUrl;
      int bestScore = 0;
      for (final (url, score) in checked) {
        if (url != null && score > bestScore) {
          bestScore = score;
          bestUrl = url;
        }
      }
      return (bestUrl, bestScore);
    } catch (_) {
      return (null, 0);
    }
  }

  static String _normalizeAlbumForMatch(String input) {
    return _normalizeForMatch(
      input.replaceAll(
        RegExp(r'\s*[-–—]\s*(single|ep|deluxe|remixes|remastered)\s*$',
            caseSensitive: false),
        '',
      ),
    );
  }


  Future<(String?, int)> _fetchDeezerArtistPortrait({
    required String artistName,
    required List<String> trackTitles,
    required List<String> albumNames,
    List<String> rawArtistCredits = const [],
  }) async {
    final targetArtist = _normalizeForMatch(artistName);
    final normalizedTracks = trackTitles
        .map(_normalizeForMatch)
        .where((s) => s.isNotEmpty)
        .toSet();
    final normalizedAlbums = albumNames
        .map(_normalizeAlbumForMatch)
        .where((s) => s.isNotEmpty && s != 'unknown album')
        .toSet();

    // A. Search Deezer tracks with artist + track, primary credit + track, and track alone
    final queries = <String>[];
    if (trackTitles.isNotEmpty) {
      final firstTrack = trackTitles.first;
      queries.add('$artistName $firstTrack');
      for (final rawCredit in rawArtistCredits.take(1)) {
        final primaryCredit = rawCredit
            .split(RegExp(r'\s*(?:,|&|\bfeat\.?|\bft\.?|\bx\b)\s*',
                caseSensitive: false))
            .first
            .trim();
        if (primaryCredit.isNotEmpty &&
            primaryCredit.toLowerCase() != artistName.toLowerCase()) {
          queries.add('$primaryCredit $firstTrack');
        }
      }
      queries.add(firstTrack);
    }
    for (final album in albumNames.take(1)) {
      if (album.trim().isNotEmpty &&
          album.trim().toLowerCase() != 'unknown album') {
        queries.add('$artistName $album');
      }
    }

    String? bestPortrait;
    int bestScore = 0;

    // Run Deezer track queries and direct artist search in parallel
    final trackSearchFutures = queries.take(2).map((q) async {
      try {
        final uri = Uri.parse('https://api.deezer.com/search').replace(
          queryParameters: {'q': q, 'limit': '10'},
        );
        final resp = await http.get(uri).timeout(const Duration(seconds: 3));
        if (resp.statusCode != 200) return <dynamic>[];
        final decoded = json.decode(resp.body) as Map<String, dynamic>;
        return decoded['data'] as List<dynamic>? ?? [];
      } catch (_) {
        return <dynamic>[];
      }
    }).toList();

    final directArtistFuture = () async {
      try {
        final uri = Uri.parse('https://api.deezer.com/search/artist').replace(
          queryParameters: {'q': artistName, 'limit': '15'},
        );
        final resp = await http.get(uri).timeout(const Duration(seconds: 3));
        if (resp.statusCode != 200) return <dynamic>[];
        final decoded = json.decode(resp.body) as Map<String, dynamic>;
        return decoded['data'] as List<dynamic>? ?? [];
      } catch (_) {
        return <dynamic>[];
      }
    }();

    final trackResults = await Future.wait(trackSearchFutures);
    final List<int> matchingTrackIdsForContributors = [];
    final rawCreditsLower =
        rawArtistCredits.map((c) => _normalizeForMatch(c)).toSet();

    for (final data in trackResults) {
      for (final raw in data) {
        final item = raw as Map<String, dynamic>;
        final trackNorm =
            _normalizeForMatch(item['title'] as String? ?? '');
        final trackMatches = trackNorm.isNotEmpty &&
            normalizedTracks.any((t) =>
                trackNorm == t ||
                (t.length >= 3 && trackNorm.contains(t)) ||
                (trackNorm.length >= 3 && t.contains(trackNorm)));

        final artistObj = item['artist'] as Map<String, dynamic>?;
        if (artistObj == null) continue;

        final name = artistObj['name'] as String? ?? '';
        final normName = _normalizeForMatch(name);

        if (trackMatches && item['id'] is int) {
          final artistInCredits = rawCreditsLower.any((c) => c.contains(normName));
          if (artistInCredits) {
            matchingTrackIdsForContributors.insert(0, item['id'] as int);
          } else if (matchingTrackIdsForContributors.length < 5) {
            matchingTrackIdsForContributors.add(item['id'] as int);
          }
        }
        final isExactName = normName == targetArtist;
        final isSimilarName = normName.startsWith(targetArtist) ||
            targetArtist.startsWith(normName);
        if (!isExactName && !isSimilarName) continue;

        final pic = (artistObj['picture_xl'] as String?) ??
            (artistObj['picture_big'] as String?) ??
            '';
        if (pic.isEmpty || pic.contains('/artist//')) continue;

        final albumObj = item['album'] as Map<String, dynamic>?;
        final albumNorm =
            _normalizeAlbumForMatch(albumObj?['title'] as String? ?? '');

        int score = isExactName ? 10 : 2;
        if (trackMatches) {
          score += 20;
        }
        if (albumNorm.isNotEmpty &&
            normalizedAlbums.any((a) =>
                albumNorm == a ||
                (a.length >= 3 && albumNorm.contains(a)) ||
                (albumNorm.length >= 3 && a.contains(albumNorm)))) {
          score += 25;
        }

        // Only allow non-exact spelling variants (e.g. Luci -> Lucii) when
        // verified by a matching track or album from the library.
        if (!isExactName && score < 25) continue;

        if (score > bestScore) {
          bestScore = score;
          bestPortrait = pic;
        }
      }
    }

    if (bestPortrait != null && bestScore >= 25) {
      return (bestPortrait, bestScore);
    }

    // Check Deezer track contributors for featured/collab artists (e.g. "DALEXO, MCN2 & Adalaide Adams")
    if (matchingTrackIdsForContributors.isNotEmpty) {
      final contribResults = await Future.wait(
        matchingTrackIdsForContributors.take(4).map((trackId) async {
          try {
            final uri = Uri.parse('https://api.deezer.com/track/$trackId');
            final resp =
                await http.get(uri).timeout(const Duration(seconds: 3));
            if (resp.statusCode != 200) return null;
            final decoded = json.decode(resp.body) as Map<String, dynamic>;
            final contributors =
                decoded['contributors'] as List<dynamic>? ?? [];
            for (final c in contributors) {
              final cObj = c as Map<String, dynamic>;
              final cName = _normalizeForMatch(cObj['name'] as String? ?? '');
              if (cName == targetArtist) {
                var pic = (cObj['picture_xl'] as String?) ??
                    (cObj['picture_big'] as String?) ??
                    (cObj['picture_medium'] as String?) ??
                    '';
                if ((pic.isEmpty || pic.contains('/artist//')) &&
                    cObj['id'] != null) {
                  try {
                    final aResp = await http
                        .get(Uri.parse(
                            'https://api.deezer.com/artist/${cObj['id']}'))
                        .timeout(const Duration(seconds: 3));
                    if (aResp.statusCode == 200) {
                      final aDecoded =
                          json.decode(aResp.body) as Map<String, dynamic>;
                      pic = (aDecoded['picture_xl'] as String?) ??
                          (aDecoded['picture_big'] as String?) ??
                          (aDecoded['picture_medium'] as String?) ??
                          '';
                    }
                  } catch (_) {}
                }
                if (pic.isNotEmpty && !pic.contains('/artist//')) {
                  pic = pic.replaceAll('250x250', '1000x1000');
                  return pic;
                }
              }
            }
          } catch (_) {}
          return null;
        }),
      );
      for (final pic in contribResults) {
        if (pic != null) return (pic, 50);
      }
    }

    final directArtists = await directArtistFuture;
    final exactDeezerCandidates = <Map<String, dynamic>>[];
    for (final raw in directArtists) {
      final artistObj = raw as Map<String, dynamic>;
      final name = artistObj['name'] as String? ?? '';
      final pic = (artistObj['picture_xl'] as String?) ??
          (artistObj['picture_big'] as String?) ??
          '';
      if (pic.isEmpty || pic.contains('/artist//')) continue;
      if (_normalizeForMatch(name) == targetArtist) {
        exactDeezerCandidates.add(artistObj);
      }
    }

    if (exactDeezerCandidates.isEmpty) {
      return bestScore >= 25 ? (bestPortrait, bestScore) : (null, 0);
    }

    // If Deezer has a single exact-name artist (no homonyms), return it directly.
    if (exactDeezerCandidates.length == 1) {
      final obj = exactDeezerCandidates.first;
      final pic = (obj['picture_xl'] as String?) ??
          (obj['picture_big'] as String?) ??
          '';
      if (pic.isNotEmpty) {
        return (pic, 25);
      }
    }

    // Verify each exact-name Deezer artist against their albums and top tracks in parallel.
    // Note: Deezer's /albums and /top endpoints return [] for region-restricted catalogs
    // even when the artist & picture_xl exist. Distinguish "proven mismatch" (non-empty
    // catalog with 0 matches) from "empty/unlisted catalog" (fall back to highest nb_fan).
    final verifiedCandidates = await Future.wait(
      exactDeezerCandidates.take(5).map((artistObj) async {
        final id = artistObj['id'];
        final nbFan = (artistObj['nb_fan'] as num?)?.toInt() ?? 0;
        final pic = (artistObj['picture_xl'] as String?) ??
            (artistObj['picture_big'] as String?) ??
            '';
        int score = 10;
        bool hadCatalogData = false;
        if (id != null &&
            (normalizedAlbums.isNotEmpty || normalizedTracks.isNotEmpty)) {
          try {
            final responses = await Future.wait([
              http
                  .get(Uri.parse('https://api.deezer.com/artist/$id/albums')
                      .replace(queryParameters: {'limit': '15'}))
                  .timeout(const Duration(seconds: 3)),
              http
                  .get(Uri.parse('https://api.deezer.com/artist/$id/top')
                      .replace(queryParameters: {'limit': '15'}))
                  .timeout(const Duration(seconds: 3)),
            ]);
            if (responses[0].statusCode == 200) {
              final decoded =
                  json.decode(responses[0].body) as Map<String, dynamic>;
              final albums = decoded['data'] as List<dynamic>? ?? [];
              if (albums.isNotEmpty) hadCatalogData = true;
              for (final rawAlbum in albums) {
                final aTitle = _normalizeAlbumForMatch(
                    (rawAlbum as Map<String, dynamic>)['title'] as String? ??
                        '');
                if (aTitle.isEmpty) continue;
                if (normalizedAlbums.any((libA) =>
                    aTitle == libA ||
                    aTitle.contains(libA) ||
                    libA.contains(aTitle))) {
                  score += 25;
                }
                if (normalizedTracks.any((t) =>
                    aTitle == t || aTitle.contains(t) || t.contains(aTitle))) {
                  score += 15;
                }
              }
            }
            if (responses[1].statusCode == 200) {
              final decoded =
                  json.decode(responses[1].body) as Map<String, dynamic>;
              final tracks = decoded['data'] as List<dynamic>? ?? [];
              if (tracks.isNotEmpty) hadCatalogData = true;
              for (final rawTrack in tracks) {
                final tTitle = _normalizeForMatch(
                    (rawTrack as Map<String, dynamic>)['title'] as String? ??
                        '');
                if (tTitle.isEmpty) continue;
                if (normalizedTracks.any((t) =>
                    tTitle == t || tTitle.contains(t) || t.contains(tTitle))) {
                  score += 20;
                }
              }
            }
          } catch (_) {}
        }
        return (pic, score, hadCatalogData, nbFan);
      }),
    );

    // 1. Prefer any verified match (score >= 25)
    String? fallbackUnlistedPic;
    int fallbackMaxFans = -1;
    for (final (pic, score, hadCatalogData, nbFan) in verifiedCandidates) {
      if (score > bestScore) {
        bestScore = score;
        bestPortrait = pic;
      }
      if (!hadCatalogData && nbFan > fallbackMaxFans && pic.isNotEmpty) {
        fallbackMaxFans = nbFan;
        fallbackUnlistedPic = pic;
      }
    }

    if (bestScore >= 25 && bestPortrait != null) {
      return (bestPortrait, bestScore);
    }
    // Only use an unlisted-catalog Deezer portrait when there is a single
    // exact-name artist on Deezer; never guess among multiple unverified homonyms.
    if (exactDeezerCandidates.length == 1 && fallbackUnlistedPic != null) {
      return (fallbackUnlistedPic, 25);
    }
    return (null, 0);
  }

  static const Set<String> _electronicGenreFamily = {
    'dance',
    'electronic',
    'house',
    'trance',
    'techno',
    'dubstep',
    'edm',
    'electronica',
    'drum & bass',
    'garage',
    'ambient',
    'downtempo',
    'breakbeat',
  };

  static bool _genresCompatible(
      Set<String> inferredGenres, String candidateGenre) {
    final c = candidateGenre.trim().toLowerCase();
    if (inferredGenres.contains(c)) return true;
    final cIsElectronic = _electronicGenreFamily.contains(c);
    if (cIsElectronic &&
        inferredGenres.any((g) => _electronicGenreFamily.contains(g))) {
      return true;
    }
    return false;
  }

  static String _foldDiacritics(String s) {
    const map = {
      'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a',
      'ă': 'a', 'ą': 'a', 'æ': 'ae',
      'ç': 'c', 'ć': 'c', 'č': 'c', 'ĉ': 'c',
      'ď': 'd', 'đ': 'd',
      'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ĕ': 'e', 'ė': 'e',
      'ę': 'e', 'ě': 'e',
      'ĝ': 'g', 'ğ': 'g',
      'ĥ': 'h',
      'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ĩ': 'i', 'ī': 'i', 'į': 'i',
      'ı': 'i',
      'ĵ': 'j',
      'ķ': 'k',
      'ĺ': 'l', 'ļ': 'l', 'ľ': 'l', 'ł': 'l',
      'ñ': 'n', 'ń': 'n', 'ņ': 'n', 'ň': 'n',
      'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o',
      'ő': 'o', 'œ': 'oe',
      'ŕ': 'r', 'ř': 'r',
      'ś': 's', 'ŝ': 's', 'ş': 's', 'š': 's', 'ß': 'ss',
      'ţ': 't', 'ť': 't',
      'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ũ': 'u', 'ū': 'u', 'ů': 'u',
      'ű': 'u', 'ų': 'u',
      'ŵ': 'w',
      'ý': 'y', 'ÿ': 'y', 'ŷ': 'y',
      'ź': 'z', 'ż': 'z', 'ž': 'z',
    };
    final buf = StringBuffer();
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      buf.write(map[ch] ?? ch);
    }
    return buf.toString();
  }

  static String _normalizeForMatch(String input) {
    final lowered = _foldDiacritics(input.toLowerCase());
    return lowered
        .replaceAll(RegExp(r'\s*\([^)]*\)|\s*\[[^\]]*\]'), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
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

  Future<List<ITunesAlbum>> getArtistAlbumArtworks({
    required int artistId,
    int limit = 10,
    bool forceRefresh = false,
  }) async {
    await ensureDiskCacheLoaded();
    if (!forceRefresh && _albumsSessionCache.containsKey(artistId)) {
      final cached = _albumsSessionCache[artistId]!;
      // Only serve from cache when it has enough items for the requested limit.
      if (cached.length >= limit || limit <= 1) {
        return cached.take(limit).toList();
      }
    }
    if (await NetworkPolicy.isOfflineModeEnabled()) return [];
    final uri = Uri.parse('https://itunes.apple.com/lookup').replace(queryParameters: {
      'id': '$artistId',
      'entity': 'album',
      'limit': '$limit',
    });

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) return [];

      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? [];

      // Skip first result (artist info) and get albums
      final albums = results.skip(1).toList();

      final parsed = albums
          .map((item) {
            final albumName = item['collectionName'] as String? ?? '';
            final artwork = (item['artworkUrl100'] as String? ?? '')
                .replaceAll('100x100bb', '400x400bb');
            return ITunesAlbum(
              albumName: albumName,
              artworkUrl: artwork,
            );
          })
          .where((album) => album.artworkUrl.isNotEmpty)
          .toList();
      _albumsSessionCache[artistId] = parsed;
      _schedulePersistDiskCache();
      return parsed;
    } catch (_) {
      return [];
    }
  }

  Future<List<ITunesRelease>> getArtistLatestReleases({
    required int artistId,
    int limit = 5,
  }) async {
    if (artistId == 0 || await NetworkPolicy.isOfflineModeEnabled()) return [];
    final uri = Uri.parse('https://itunes.apple.com/lookup').replace(
      queryParameters: {
        'id': '$artistId',
        'entity': 'album',
        'limit': '$limit',
        'sort': 'recent',
      },
    );
    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) return [];
      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final results = decoded['results'] as List<dynamic>? ?? [];
      return results
          .skip(1)
          .map((raw) {
            final item = raw as Map<String, dynamic>;
            final dateStr = item['releaseDate'] as String? ?? '';
            final releaseDate = DateTime.tryParse(dateStr);
            final artwork = (item['artworkUrl100'] as String? ?? '')
                .replaceAll('100x100bb', '400x400bb');
            return ITunesRelease(
              artistName: item['artistName'] as String? ?? '',
              collectionName: item['collectionName'] as String? ?? '',
              artworkUrl: artwork,
              trackCount: item['trackCount'] as int? ?? 1,
              releaseDate: releaseDate,
              artistId: item['artistId'] as int? ?? artistId,
            );
          })
          .where((r) => r.collectionName.isNotEmpty && r.artworkUrl.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }
}

class ITunesRelease {
  final String artistName;
  final String collectionName;
  final String artworkUrl;
  final int trackCount;
  final DateTime? releaseDate;
  final int artistId;

  const ITunesRelease({
    required this.artistName,
    required this.collectionName,
    required this.artworkUrl,
    required this.trackCount,
    required this.releaseDate,
    required this.artistId,
  });
}
