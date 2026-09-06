import 'dart:io';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';

import '../models/radio_station.dart';
import 'all_stations_page.dart';
import 'genre_stations_page.dart';
import '../services/audio_service.dart';
import '../services/radio_browser_service.dart';
import '../services/radio_playback_guard.dart';
import '../widgets/voxel_toast.dart';
import 'playlist_page.dart';
import 'artist_page.dart';
import 'wrapped_page.dart';
import '../services/artwork_validator.dart';
import '../models/recently_played_item.dart';

void pushMaterialPage(BuildContext context, Widget page) {
  Navigator.of(context).push(
    PageRouteBuilder(
      pageBuilder: (context, animation, secondaryAnimation) =>
          RepaintBoundary(child: page),
      transitionDuration: const Duration(milliseconds: 250),
      reverseTransitionDuration: const Duration(milliseconds: 200),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        final slideAnimation = Tween(
          begin: const Offset(1.0, 0.0),
          end: Offset.zero,
        ).animate(CurvedAnimation(
          parent: animation,
          curve: Curves.fastOutSlowIn,
        ));
        return SlideTransition(
          position: slideAnimation,
          child: child,
        );
      },
    ),
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  _HomeTileMetrics _homeTileMetrics(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final tileWidth = ((screenWidth - 32.0) * 0.42).clamp(136.0, 168.0);
    final textScale = MediaQuery.textScaleFactorOf(context).clamp(1.0, 1.3);
    final rowHeight = tileWidth + 70.0 + ((textScale - 1.0) * 10.0);

    return _HomeTileMetrics(
      tileWidth: tileWidth,
      tileImageSize: tileWidth,
      rowHeight: rowHeight,
    );
  }
  // Removed direct getter for audioService. Use context.watch or context.read everywhere.

  // List all radios in the top section, with a "See All" button
  Widget _buildRadioStationRow() {
    final metrics = _homeTileMetrics(context);
    final audioService = context.watch<AudioPlayerService>();
    final validStations = _stations.where((station) {
      final streamUrl = station.streamUrl;
      return (streamUrl.startsWith('https://') || streamUrl.startsWith('http://')) &&
          !audioService.isRadioHidden(station.id);
    }).toList();
    final topStations = validStations.take(10).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 4, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Text(
                'Radio Stations',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.3,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: () =>
                    pushMaterialPage(context, AllStationsPage(stations: validStations)),
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  shape: const StadiumBorder(),
                  textStyle: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('See all'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: metrics.rowHeight,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: topStations.length,
            itemBuilder: (context, index) {
              final station = topStations[index];
              final hasArt = isValidArtwork(station.artworkUrl);
              final isStationActive = audioService.isRadioPlaying &&
                  audioService.currentRadioStation?.id == station.id;
              return GestureDetector(
                onTap: () async {
                  final blockReason =
                      await RadioPlaybackGuard.blockingMessage();
                  if (blockReason != null) {
                    VoxelToast.show(
                      context,
                      blockReason,
                    );
                    return;
                  }
                  context.read<AudioPlayerService>().playRadioStation(station);
                },
                child: Container(
                  width: metrics.tileWidth,
                  margin: const EdgeInsets.only(right: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(32),
                        child: hasArt
                            ? CachedNetworkImage(
                                imageUrl: station.artworkUrl,
                                height: metrics.tileImageSize,
                                width: metrics.tileImageSize,
                                memCacheWidth: 200,
                                memCacheHeight: 200,
                                fit: BoxFit.cover,
                                filterQuality: FilterQuality.high,
                                 errorWidget: (_, __, ___) => Container(
                                  height: metrics.tileImageSize,
                                  width: metrics.tileImageSize,
                                  color: Theme.of(context).colorScheme.primaryContainer,
                                  child: Icon(Icons.radio,
                                      color: Theme.of(context).colorScheme.onPrimaryContainer, size: 40),
                                ),
                                placeholder: (_, __) => Container(
                                  height: metrics.tileImageSize,
                                  width: metrics.tileImageSize,
                                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                                ),
                              )
                            : Container(
                                height: metrics.tileImageSize,
                                width: metrics.tileImageSize,
                                color: Theme.of(context).colorScheme.primaryContainer,
                                child: Icon(Icons.radio,
                                    color: Theme.of(context).colorScheme.onPrimaryContainer, size: 40),
                              ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        station.name,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                          color: isStationActive
                              ? Theme.of(context).colorScheme.primary
                              : Colors.white,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        station.genre,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // Genre radios with only music genres, filterable by settings
  // Removed _showNonMusicGenres, now using Provider

  Widget _buildGenreRadioRow() {
    final metrics = _homeTileMetrics(context);
    final audioService = context.watch<AudioPlayerService>();
    final validStations = _stations.where((station) {
      final streamUrl = station.streamUrl;
      return (streamUrl.startsWith('https://') || streamUrl.startsWith('http://')) &&
          !audioService.isRadioHidden(station.id);
    }).toList();
    // Simplified generic genres with artwork
    final Map<String, String> genreArtwork = {
      'Pop':
          'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=400&h=400&fit=crop',
      'Rock':
          'https://images.unsplash.com/photo-1498038432885-c6f3f1b912ee?w=400&h=400&fit=crop',
      'Jazz':
          'https://images.unsplash.com/photo-1415201364774-f6f0bb35f28f?w=400&h=400&fit=crop',
      'Classical':
          'https://images.unsplash.com/photo-1507838153414-b4b713384a76?w=400&h=400&fit=crop',
      'Electronic':
          'https://images.unsplash.com/photo-1470225620780-dba8ba36b745?w=400&h=400&fit=crop',
      'Hip-Hop':
          'https://images.unsplash.com/photo-1571330735066-03aaa9429d89?w=400&h=400&fit=crop',
      'Country':
          'https://images.unsplash.com/photo-1586348943529-beaae6c28db9?w=400&h=400&fit=crop',
      'Blues':
          'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=400&h=400&fit=crop',
      'Reggae':
          'https://images.unsplash.com/photo-1506157786151-b8491531f063?w=400&h=400&fit=crop',
      'Latin':
          'https://images.unsplash.com/photo-1516450360452-9312f5e86fc7?w=400&h=400&fit=crop',
      'News':
          'https://images.unsplash.com/photo-1504711434969-e33886168f5c?w=400&h=400&fit=crop',
      'Talk':
          'https://images.unsplash.com/photo-1589903308904-1010c2294adc?w=400&h=400&fit=crop',
      'Sports':
          'https://images.unsplash.com/photo-1571019613454-1cb2f99b2d8b?w=400&h=400&fit=crop',
    };

    final musicGenres = [
      'Jazz',
      'Electronic',
      'Classical',
      'Pop',
      'Country',
      'Rock',
      'Latin',
      'Hip-Hop'
    ];
    final allGenres = musicGenres;

    final genreMap = <String, List<RadioStation>>{};

    // Map stations to simplified genres
    for (var station in validStations) {
      final stationGenre = station.genre.toLowerCase();
      for (var genre in allGenres) {
        if (_isGenreMatch(stationGenre, genre.toLowerCase())) {
          genreMap.putIfAbsent(genre, () => []).add(station);
          break; // Only add to first matching genre to avoid duplicates
        }
      }
    }

    // Use the defined order from allGenres, only including genres that have stations
    final displayedGenres =
        allGenres.where((genre) => genreMap.containsKey(genre)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSection('Genre Radios'),
        SizedBox(
          height: metrics.rowHeight,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: displayedGenres.length,
            itemBuilder: (context, index) {
              final genre = displayedGenres[index];
              final stations = genreMap[genre]!;
              final artworkUrl = genreArtwork[genre] ??
                  'https://images.unsplash.com/photo-1493225457124-a3eb161ffa5f?w=400&h=400&fit=crop';

              return GestureDetector(
                onTap: () {
                  // Navigate to genre stations page with Cupertino transition
                  pushMaterialPage(
                    context,
                    GenreStationsPage(
                      genre: genre,
                      stations: stations,
                    ),
                  );
                },
                child: Container(
                  width: metrics.tileWidth,
                  margin: const EdgeInsets.only(right: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(32),
                        child: CachedNetworkImage(
                          imageUrl: artworkUrl,
                          height: metrics.tileImageSize,
                          width: metrics.tileImageSize,
                          fit: BoxFit.cover,
                          memCacheWidth: 300,
                          memCacheHeight: 300,
                          filterQuality: FilterQuality.low,
                          errorWidget: (_, __, ___) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            color: Theme.of(context).colorScheme.primaryContainer,
                            child: Icon(Icons.radio,
                                color: Theme.of(context).colorScheme.onPrimaryContainer, size: 40),
                          ),
                          placeholder: (_, __) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            color: Theme.of(context).colorScheme.surfaceContainerHigh,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        genre,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${stations.length} stations',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // Removed unused _selectedGenre
  List<RadioStation> _stations = [];
  // Removed unused _genres, _loadingGenres, and _loadingStations
  final RadioBrowserService _radioService = RadioBrowserService();

  @override
  void initState() {
    super.initState();
    _initGenresAndStations();
  }

  Future<void> _initGenresAndStations() async {
    // Fetch genres and top stations in parallel
    final genresFuture = _radioService.fetchGenres();
    final stationsFuture = _radioService.fetchTopStations(limit: 200);

    await genresFuture;
    final stations = await stationsFuture;

    if (mounted) {
      setState(() {
        _stations = stations;
      });
    }
  }

  // Removed unused _fetchStations

  // List<RadioStation> get _filteredStations => _stations;

  @override
  Widget build(BuildContext context) {
    // Use context.watch everywhere for consistency
    return CustomScrollView(
      physics: const BouncingScrollPhysics(),
      slivers: [
        SliverAppBar(
          floating: true,
          snap: true,
          backgroundColor: Theme.of(context).colorScheme.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          titleSpacing: 0,
          toolbarHeight: 68,
          title: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 0, 0),
            child: Text(
              'Listen Now',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurface,
                fontSize: 28,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildRecentlyPlayedRow(),
              _buildForYouRow(),
              _buildRadioStationRow(),
              _buildGenreRadioRow(),
              _buildWrappedTrackerCard(),
              SizedBox(height: MediaQuery.of(context).padding.bottom + 16.0),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSection(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: Theme.of(context).colorScheme.onSurface,
          letterSpacing: -0.3,
        ),
      ),
    );
  }

  // --- For You Row (Liked Songs Playlist) ---
  Widget _buildForYouRow() {
    final metrics = _homeTileMetrics(context);
    final audioService = context.watch<AudioPlayerService>();
    final likedFiles = audioService.getPlaylistSongs('liked').reversed.toList();
    final customPlaylists = audioService.customPlaylists;
    final scheme = Theme.of(context).colorScheme;

    // Same blending helpers as Recently Played row
    Color themedColor(Color raw) => Color.lerp(raw, scheme.surface, 0.70) ?? raw;
    Color gradientEnd(Color base) {
      final mixed = Color.lerp(base, scheme.primary, 0.15) ?? base;
      return Color.lerp(mixed, Colors.black, 0.20) ?? base;
    }

    final items = <_RecentlyPlayedItem>[];

    if (likedFiles.isNotEmpty) {
      items.add(
        _RecentlyPlayedItem(
          title: 'Liked Songs',
          subtitle: '${likedFiles.length} song${likedFiles.length == 1 ? '' : 's'}',
          icon: Icons.favorite,
          color: themedColor(scheme.primaryContainer),
          onTap: () {
            pushMaterialPage(
              context,
              PlaylistPage(
                playlistId: 'liked',
                title: 'Liked Songs',
                icon: Icons.favorite,
                allowReorder: true,
              ),
            );
          },
        ),
      );
    }

    for (final playlist in customPlaylists) {
      final songs = audioService.getPlaylistSongs(playlist.id);
      if (songs.isEmpty) continue;

      final rawColor = playlist.artworkColor != null
          ? Color(playlist.artworkColor!)
          : scheme.tertiaryContainer;

      items.add(
        _RecentlyPlayedItem(
          title: playlist.name,
          subtitle: '${songs.length} song${songs.length == 1 ? '' : 's'}',
          icon: Icons.queue_music,
          color: themedColor(rawColor),
          imagePath: playlist.artworkPath,
          onTap: () {
            pushMaterialPage(
              context,
              PlaylistPage(
                playlistId: playlist.id,
                title: playlist.name,
                icon: Icons.queue_music,
                allowReorder: true,
              ),
            );
          },
        ),
      );
    }

    if (items.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSection('For You'),
        SizedBox(
          height: metrics.rowHeight,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: items.length > 10 ? 10 : items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              return GestureDetector(
                onTap: item.onTap,
                child: Container(
                  width: metrics.tileWidth,
                  margin: const EdgeInsets.only(right: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      item.imagePath != null && item.imagePath!.isNotEmpty
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.file(
                                File(item.imagePath!),
                                height: metrics.tileImageSize,
                                width: metrics.tileImageSize,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                  height: metrics.tileImageSize,
                                  width: metrics.tileImageSize,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: [item.color, gradientEnd(item.color)],
                                    ),
                                  ),
                                  child: Icon(item.icon,
                                      color: Colors.white, size: 40),
                                ),
                              ),
                            )
                          : Container(
                              height: metrics.tileImageSize,
                              width: metrics.tileImageSize,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [item.color, gradientEnd(item.color)],
                                ),
                              ),
                              child: Icon(item.icon,
                                  color: Colors.white, size: 40),
                            ),
                      const SizedBox(height: 12),
                      Text(
                        item.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.subtitle,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  // --- Recently Played Row ---
  Widget _buildRecentlyPlayedRow() {
    final metrics = _homeTileMetrics(context);
    final audioService = context.watch<AudioPlayerService>();
    // Exclude individual song tracks from Home Recently Played row (show playlists, radios, and artists)
    final items = audioService.recentlyPlayedItems
        .where((i) => i.type != 'song')
        .toList();

    if (items.isEmpty) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final primaryContainer = scheme.primaryContainer;
    final secondaryContainer = scheme.secondaryContainer;
    final tertiaryContainer = scheme.tertiaryContainer;
    final surface = scheme.surface;
    final primary = scheme.primary;

    // Helper: blend raw color with theme surface (70%) so it feels native to dark/light theme
    Color themedColor(Color raw) =>
        Color.lerp(raw, surface, 0.70) ?? raw;
    // Helper: gradient end — blend toward theme primary then darken slightly
    Color gradientEnd(Color base) {
      final mixed = Color.lerp(base, primary, 0.15) ?? base;
      return Color.lerp(mixed, Colors.black, 0.20) ?? base;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSection('Recently Played'),
        SizedBox(
          height: metrics.rowHeight,
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: items.length > 10 ? 10 : items.length,
            itemBuilder: (context, index) {
              final RecentlyPlayedItem item = items[index];

              // Tap action
              final VoidCallback onTap = () async {
                if (item.type == 'artist' || item.id.startsWith('artist-')) {
                  final artistName = item.title.startsWith('artist-')
                      ? item.title.replaceFirst('artist-', '')
                      : (item.id.startsWith('artist-') ? item.id.replaceFirst('artist-', '') : item.title);
                  final artistSongs = audioService.getSongsByArtist(artistName);
                  final artwork = audioService.getArtistArtwork(artistName);
                  pushMaterialPage(
                    context,
                    ArtistPage(
                      artistName: artistName,
                      songs: artistSongs,
                      artistArtwork: artwork,
                    ),
                  );
                } else if (item.type == 'playlist') {
                  pushMaterialPage(
                    context,
                    PlaylistPage(
                      playlistId: item.id,
                      title: item.id == 'offline' ? 'Offline' : item.title,
                      icon: item.id == 'liked' ? Icons.favorite : Icons.queue_music,
                      allowReorder: true,
                    ),
                  );
                } else if (item.type == 'radio') {
                  if (item.radioStation != null) {
                    final blockReason = await RadioPlaybackGuard.blockingMessage();
                    if (blockReason != null) {
                      VoxelToast.show(context, blockReason);
                      return;
                    }
                    audioService.playRadioStation(item.radioStation!);
                  }
                } else if (item.type == 'song') {
                  audioService.playFile(File(item.id));
                }
              };

              // Fallback Icon and Color selection
              IconData fallbackIcon;
              Color fallbackBgColor;
              if (item.type == 'artist' || item.id.startsWith('artist-')) {
                fallbackIcon = Icons.person_rounded;
                fallbackBgColor = secondaryContainer;
              } else if (item.type == 'playlist') {
                if (item.id == 'liked') {
                  fallbackIcon = Icons.favorite;
                  fallbackBgColor = primaryContainer;
                } else if (item.id == 'offline') {
                  fallbackIcon = Icons.offline_pin_rounded;
                  fallbackBgColor = secondaryContainer;
                } else {
                  fallbackIcon = Icons.queue_music;
                  // Resolve dynamic playlist color, blended with theme surface
                  final playlistObj = audioService.getCustomPlaylist(item.id);
                  final rawColor = playlistObj?.artworkColor != null
                      ? Color(playlistObj!.artworkColor!)
                      : tertiaryContainer;
                  fallbackBgColor = themedColor(rawColor);
                }
              } else if (item.type == 'radio') {
                fallbackIcon = Icons.radio_rounded;
                fallbackBgColor = primaryContainer;
              } else {
                fallbackIcon = Icons.music_note_rounded;
                fallbackBgColor = tertiaryContainer;
              }

              // Artwork Widget builder
              final String effectiveArtwork = item.artwork.isNotEmpty
                  ? item.artwork
                  : ((item.type == 'artist' || item.id.startsWith('artist-'))
                      ? (audioService.getArtistArtwork(item.title.startsWith('artist-')
                              ? item.title.replaceFirst('artist-', '')
                              : (item.id.startsWith('artist-') ? item.id.replaceFirst('artist-', '') : item.title)) ?? '')
                      : '');

              Widget artworkWidget;
              if (effectiveArtwork.isNotEmpty) {
                if (effectiveArtwork.startsWith('http://') || effectiveArtwork.startsWith('https://')) {
                  artworkWidget = isValidArtwork(effectiveArtwork)
                      ? CachedNetworkImage(
                          imageUrl: effectiveArtwork,
                          height: metrics.tileImageSize,
                          width: metrics.tileImageSize,
                          fit: BoxFit.cover,
                          memCacheWidth: 300,
                          memCacheHeight: 300,
                          filterQuality: FilterQuality.low,
                          placeholder: (_, __) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            color: Theme.of(context).colorScheme.surfaceContainerHigh,
                          ),
                          errorWidget: (_, __, ___) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [fallbackBgColor, fallbackBgColor.withOpacity(0.5)],
                              ),
                            ),
                            child: Icon(fallbackIcon, color: Colors.white, size: 40),
                          ),
                        )
                      : Container(
                          height: metrics.tileImageSize,
                          width: metrics.tileImageSize,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [fallbackBgColor, gradientEnd(fallbackBgColor)],
                            ),
                          ),
                          child: Icon(fallbackIcon, color: Colors.white, size: 40),
                        );
                } else {
                  final artFile = File(effectiveArtwork);
                  artworkWidget = artFile.existsSync()
                      ? Image.file(
                          artFile,
                          height: metrics.tileImageSize,
                          width: metrics.tileImageSize,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [fallbackBgColor, fallbackBgColor.withOpacity(0.5)],
                              ),
                            ),
                            child: Icon(fallbackIcon, color: Colors.white, size: 40),
                          ),
                        )
                      : Container(
                          height: metrics.tileImageSize,
                          width: metrics.tileImageSize,
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [fallbackBgColor, gradientEnd(fallbackBgColor)],
                            ),
                          ),
                          child: Icon(fallbackIcon, color: Colors.white, size: 40),
                        );
                }
              } else {
                artworkWidget = Container(
                  height: metrics.tileImageSize,
                  width: metrics.tileImageSize,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [fallbackBgColor, gradientEnd(fallbackBgColor)],
                    ),
                  ),
                  child: Icon(fallbackIcon, color: Colors.white, size: 40),
                );
              }

              return GestureDetector(
                onTap: onTap,
                child: Container(
                  width: metrics.tileWidth,
                  margin: const EdgeInsets.only(right: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(
                          (item.type == 'artist' || item.id.startsWith('artist-'))
                              ? metrics.tileImageSize / 2
                              : (item.type == 'radio' ? 32.0 : 12.0),
                        ),
                        child: artworkWidget,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        item.id == 'offline' ? 'Offline' : item.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        item.subtitle,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 14,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }  // --- Rewind Listening History Tracker Card ---
  Widget _buildWrappedTrackerCard() {
    final audioService = context.watch<AudioPlayerService>();
    final items = audioService.recentlyPlayedItems;

    if (items.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: () => pushMaterialPage(context, const WrappedPage()),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.3),
                width: 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.auto_awesome_rounded,
                  size: 28,
                  color: scheme.primary,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Rewind 2026',
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Your year in music & listening stats',
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSafeArtworkWidget(
    String? artworkPath, {
    required double size,
    required IconData fallbackIcon,
    required Color fallbackBg,
    required Color fallbackIconColor,
  }) {
    if (artworkPath != null && artworkPath.isNotEmpty) {
      if (artworkPath.startsWith('http://') || artworkPath.startsWith('https://')) {
        if (isValidArtwork(artworkPath)) {
          return CachedNetworkImage(
            imageUrl: artworkPath,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorWidget: (_, __, ___) => Container(
              width: size,
              height: size,
              color: fallbackBg,
              child: Icon(fallbackIcon, color: fallbackIconColor, size: size * 0.5),
            ),
          );
        }
      } else {
        final file = File(artworkPath);
        if (file.existsSync()) {
          return Image.file(
            file,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Container(
              width: size,
              height: size,
              color: fallbackBg,
              child: Icon(fallbackIcon, color: fallbackIconColor, size: size * 0.5),
            ),
          );
        }
      }
    }
    return Container(
      width: size,
      height: size,
      color: fallbackBg,
      child: Icon(fallbackIcon, color: fallbackIconColor, size: size * 0.5),
    );
  }
}

// Helper class for recently played items
class _RecentlyPlayedItem {
  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final String? imagePath;
  final VoidCallback onTap;
  _RecentlyPlayedItem({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    this.imagePath,
    required this.onTap,
  });
}

class _HomeTileMetrics {
  const _HomeTileMetrics({
    required this.tileWidth,
    required this.tileImageSize,
    required this.rowHeight,
  });

  final double tileWidth;
  final double tileImageSize;
  final double rowHeight;
}

// _isValidArtwork has been replaced by global isValidArtwork from services/artwork_validator.dart

bool _isGenreMatch(String stationGenre, String targetGenre) {
  switch (targetGenre) {
    case 'pop':
      return stationGenre.contains('pop') ||
          stationGenre.contains('top 40') ||
          stationGenre.contains('hits');
    case 'rock':
      return stationGenre.contains('rock') ||
          stationGenre.contains('metal') ||
          stationGenre.contains('alternative');
    case 'electronic':
      return stationGenre.contains('electronic') ||
          stationGenre.contains('dance') ||
          stationGenre.contains('edm') ||
          stationGenre.contains('techno') ||
          stationGenre.contains('house');
    case 'hip-hop':
      return stationGenre.contains('hip') ||
          stationGenre.contains('rap') ||
          stationGenre.contains('r&b') ||
          stationGenre.contains('rnb');
    case 'jazz':
      return stationGenre.contains('jazz') ||
          stationGenre.contains('smooth') ||
          stationGenre.contains('soul');
    case 'classical':
      return stationGenre.contains('classical') ||
          stationGenre.contains('symphony') ||
          stationGenre.contains('opera');
    case 'country':
      return stationGenre.contains('country music') ||
          stationGenre.contains('country-music') ||
          stationGenre.contains('bluegrass') ||
          stationGenre.contains('folk') ||
          stationGenre.contains('americana');
    case 'blues':
      return stationGenre.contains('blues') || stationGenre.contains('rhythm');
    case 'reggae':
      return stationGenre.contains('reggae') ||
          stationGenre.contains('ska') ||
          stationGenre.contains('caribbean');
    case 'latin':
      return stationGenre.contains('latin') ||
          stationGenre.contains('spanish') ||
          stationGenre.contains('salsa') ||
          stationGenre.contains('bachata');
    case 'news':
      return stationGenre.contains('news') || stationGenre.contains('current');
    case 'talk':
      return stationGenre.contains('talk') ||
          stationGenre.contains('discussion') ||
          stationGenre.contains('interview');
    case 'sports':
      return stationGenre.contains('sports') ||
          stationGenre.contains('football') ||
          stationGenre.contains('basketball');
    default:
      return false;
  }
}
