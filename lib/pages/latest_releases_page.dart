import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:material3_expressive_loading_indicator/material3_expressive_loading_indicator.dart';
import 'package:provider/provider.dart';

import '../models/settings_model.dart';
import '../services/audio_service.dart';
import '../services/itunes_service.dart';
import '../utils/artist_utils.dart';
import 'artist_page.dart';
import 'home_page.dart';

class LatestReleasesPage extends StatefulWidget {
  const LatestReleasesPage({super.key});

  @override
  State<LatestReleasesPage> createState() => _LatestReleasesPageState();
}

class _LatestReleasesPageState extends State<LatestReleasesPage> {
  static List<({String libraryArtist, ITunesRelease release})>? _cachedReleases;
  static DateTime? _cacheTimestamp;
  static String _cachedArtistSig = '';
  static const Duration _cacheTtl = Duration(minutes: 20);

  final ITunesService _itunesService = ITunesService();
  bool _loading = true;
  bool _refreshing = false;
  List<({String libraryArtist, ITunesRelease release})> _releases = [];

  @override
  void initState() {
    super.initState();
    _loadReleases();
  }

  Future<void> _loadReleases({bool forceRefresh = false}) async {
    final audioService = context.read<AudioPlayerService>();
    final followedArtists = context.read<SettingsModel>().followedArtists;
    final offlineFiles = audioService.getPlaylistSongs('offline');
    final Map<String, ({List<String> tracks, List<String> albums, List<String> credits})>
        artistHints = {};

    for (final file in offlineFiles) {
      final song = audioService.getSongFromFile(file);
      final names = ArtistUtils.splitArtists(song.artist);
      for (final rawName in names) {
        final name = rawName.trim();
        if (name.isEmpty || name.toLowerCase() == 'unknown artist') continue;
        final bucket = artistHints.putIfAbsent(
          name,
          () => (tracks: <String>[], albums: <String>[], credits: <String>[]),
        );
        if (song.title.isNotEmpty && bucket.tracks.length < 4) {
          bucket.tracks.add(song.title);
        }
        if (song.album.isNotEmpty &&
            song.album.toLowerCase() != 'unknown album' &&
            bucket.albums.length < 3) {
          bucket.albums.add(song.album);
        }
        if (song.artist.isNotEmpty && bucket.credits.length < 2) {
          bucket.credits.add(song.artist);
        }
      }
    }

    // Prioritize followed artists; fall back to library artists if none are followed.
    final List<String> artists;
    if (followedArtists.isNotEmpty) {
      final byLower = {
        for (final k in artistHints.keys) k.toLowerCase(): k,
      };
      artists = followedArtists.map((f) {
        final matched = byLower[f.toLowerCase()];
        if (matched != null) return matched;
        artistHints.putIfAbsent(
          f,
          () => (tracks: <String>[], albums: <String>[], credits: <String>[]),
        );
        return f;
      }).toList();
    } else {
      artists = artistHints.keys.take(15).toList();
    }
    final artistSig = '${followedArtists.isNotEmpty ? "F" : "L"}:${artists.join('|')}';
    final now = DateTime.now();
    final hasValidCache = !forceRefresh &&
        _cachedReleases != null &&
        _cachedArtistSig == artistSig &&
        _cacheTimestamp != null &&
        now.difference(_cacheTimestamp!) < _cacheTtl;

    if (hasValidCache) {
      if (mounted) {
        setState(() {
          _releases = List.of(_cachedReleases!);
          _loading = false;
        });
      }
      return;
    }

    // Show stale cache immediately while refreshing in the background
    if (!forceRefresh &&
        _cachedReleases != null &&
        _cachedReleases!.isNotEmpty &&
        mounted) {
      setState(() {
        _releases = List.of(_cachedReleases!);
        _loading = false;
        _refreshing = true;
      });
    } else if (mounted) {
      setState(() {
        _loading = _releases.isEmpty;
        _refreshing = _releases.isNotEmpty;
      });
    }

    final collected = <({String libraryArtist, ITunesRelease release})>[];
    final seen = <String>{};

    // Fetch in batches of 6 and render progressively as batches arrive
    for (int i = 0; i < artists.length; i += 6) {
      if (!mounted) return;
      final batch = artists.skip(i).take(6);
      final batchResults = await Future.wait(
        batch.map((artistName) async {
          final hints = artistHints[artistName]!;
          final info = await _itunesService.resolveArtistForLibrary(
            artistName: artistName,
            trackTitles: hints.tracks,
            albumNames: hints.albums,
            rawArtistCredits: hints.credits,
          );
          if (info == null || info.artistId == 0) {
            return <({String libraryArtist, ITunesRelease release})>[];
          }
          final rels = await _itunesService.getArtistLatestReleases(
            artistId: info.artistId,
            limit: 4,
          );
          return rels
              .map((r) => (libraryArtist: artistName, release: r))
              .toList();
        }),
      );
      bool addedAny = false;
      for (final list in batchResults) {
        for (final entry in list) {
          final key =
              '${entry.libraryArtist.toLowerCase()}::${entry.release.collectionName.toLowerCase()}';
          if (seen.add(key)) {
            collected.add(entry);
            addedAny = true;
          }
        }
      }
      if (addedAny && mounted) {
        collected.sort((a, b) {
          final da =
              a.release.releaseDate ?? DateTime.fromMillisecondsSinceEpoch(0);
          final db =
              b.release.releaseDate ?? DateTime.fromMillisecondsSinceEpoch(0);
          return db.compareTo(da);
        });
        setState(() {
          _releases = List.of(collected);
          _loading = false;
        });
      }
    }

    _cachedReleases = List.of(collected);
    _cacheTimestamp = DateTime.now();
    _cachedArtistSig = artistSig;

    if (mounted) {
      setState(() {
        _releases = collected;
        _loading = false;
        _refreshing = false;
      });
    }
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt).inDays;
    if (diff <= 0) return 'Today';
    if (diff == 1) return '1 day ago';
    if (diff < 30) return '$diff days ago';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[dt.month - 1]} ${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.read<AudioPlayerService>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          'Latest Releases',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          if (_refreshing)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: ExpressiveLoadingIndicator(color: scheme.primary),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: 'Refresh releases',
              onPressed: () => _loadReleases(forceRefresh: true),
            ),
        ],
      ),
      body: _loading
          ? Center(
              child: SizedBox(
                width: 44,
                height: 44,
                child: ExpressiveLoadingIndicator(color: scheme.primary),
              ),
            )
          : _releases.isEmpty
              ? Center(
                  child: Text(
                    'No recent releases found for your library artists',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 15,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    8,
                    16,
                    MediaQuery.of(context).padding.bottom + 24,
                  ),
                  itemCount: _releases.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final entry = _releases[index];
                    final r = entry.release;
                    final dateLabel = _formatDate(r.releaseDate);
                    final songsLabel =
                        '${r.trackCount} ${r.trackCount == 1 ? 'song' : 'songs'}';
                    final meta = dateLabel.isNotEmpty
                        ? '$songsLabel • $dateLabel'
                        : songsLabel;

                    return Material(
                      color: scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(20),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () {
                          final artistSongs =
                              audioService.getSongsByArtist(entry.libraryArtist);
                          final artwork =
                              audioService.getArtistArtwork(entry.libraryArtist);
                          pushMaterialPage(
                            context,
                            ArtistPage(
                              artistName: entry.libraryArtist,
                              songs: artistSongs,
                              artistArtwork: artwork,
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: CachedNetworkImage(
                                  imageUrl: r.artworkUrl,
                                  width: 72,
                                  height: 72,
                                  memCacheWidth: 216,
                                  memCacheHeight: 216,
                                  fit: BoxFit.cover,
                                  placeholder: (_, __) => Container(
                                    width: 72,
                                    height: 72,
                                    color: scheme.surfaceContainerHighest,
                                  ),
                                  errorWidget: (_, __, ___) => Container(
                                    width: 72,
                                    height: 72,
                                    color: scheme.primaryContainer,
                                    child: Icon(
                                      Icons.album_rounded,
                                      color: scheme.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      r.collectionName,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: scheme.onSurface,
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                        height: 1.2,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      r.artistName.isNotEmpty
                                          ? r.artistName
                                          : entry.libraryArtist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: scheme.primary,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      meta,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                Icons.chevron_right_rounded,
                                color: scheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}
