import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/radio_station.dart';
import 'all_stations_page.dart';
import 'genre_stations_page.dart';
import '../services/audio_service.dart';
import '../services/radio_browser_service.dart';
import '../services/radio_playback_guard.dart';
import '../widgets/voxel_toast.dart';
import '../widgets/squishy_action_button.dart';
import 'playlist_page.dart';
import 'artist_page.dart';
import 'wrapped_page.dart';
import 'recents_page.dart';
import 'latest_releases_page.dart';
import 'profile_page.dart';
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
  final VoidCallback? onOpenProfileDrawer;

  const HomePage({super.key, this.onOpenProfileDrawer});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  _HomeTileMetrics _homeTileMetrics(BuildContext context, {double scale = 1.0}) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final baseTileWidth = ((screenWidth - 32.0) * 0.34).clamp(116.0, 136.0);
    final tileWidth = (baseTileWidth * scale).clamp(96.0, 164.0);
    final textScale = MediaQuery.textScaleFactorOf(context).clamp(1.0, 1.3);
    final rowHeight = tileWidth + 86.0 + ((textScale - 1.0) * 16.0);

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
    return _buildSectionCard(
      title: 'Radio Stations',
      trailing: Material(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => pushMaterialPage(
              context, AllStationsPage(stations: validStations)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              'See all',
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
      child: SizedBox(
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
                                filterQuality: FilterQuality.low,
                                fadeInDuration: Duration.zero,
                                fadeOutDuration: Duration.zero,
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
                      const SizedBox(height: 10),
                      Text(
                        station.name,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          height: 1.2,
                          color: isStationActive
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.onSurface,
                        ),
                        maxLines: 2,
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
    return _buildSectionCard(
      title: 'Genre Radios',
      child: SizedBox(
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
                          fadeInDuration: Duration.zero,
                          fadeOutDuration: Duration.zero,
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
    );
  }

  // Removed unused _selectedGenre
  List<RadioStation> _stations = [];
  // Removed unused _genres, _loadingGenres, and _loadingStations
  final RadioBrowserService _radioService = RadioBrowserService();
  String _profileName = 'Voxel';
  String? _profileAvatarPath;
  int _profileIconIndex = 0;

  @override
  void initState() {
    super.initState();
    _initGenresAndStations();
    _loadUserProfile();
    UserProfilePrefs.profileVersion.addListener(_loadUserProfile);
  }

  @override
  void dispose() {
    UserProfilePrefs.profileVersion.removeListener(_loadUserProfile);
    super.dispose();
  }

  Future<void> _loadUserProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(UserProfilePrefs.nameKey) ?? '';
    final avatar = prefs.getString(UserProfilePrefs.avatarPathKey);
    final iconIdx = prefs.getInt(UserProfilePrefs.iconIndexKey) ?? 0;
    if (!mounted) return;
    setState(() {
      _profileName = name.isNotEmpty ? name : 'Voxel';
      _profileAvatarPath = avatar;
      _profileIconIndex =
          iconIdx.clamp(0, UserProfilePrefs.avatarIcons.length - 1);
    });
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
      cacheExtent: 600.0,
      slivers: [
        SliverAppBar(
          floating: true,
          snap: true,
          backgroundColor: Theme.of(context).colorScheme.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          titleSpacing: 0,
          toolbarHeight: 74,
          title: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                Tooltip(
                  message: _profileName,
                  child: Material(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: widget.onOpenProfileDrawer ?? _openProfileDrawer,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: (_profileAvatarPath != null &&
                                _profileAvatarPath!.isNotEmpty)
                            ? Image.file(
                                File(_profileAvatarPath!),
                                width: 44,
                                height: 44,
                                cacheWidth: 132,
                                cacheHeight: 132,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Icon(
                                  UserProfilePrefs
                                      .avatarIcons[_profileIconIndex],
                                  size: 22,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onPrimaryContainer,
                                ),
                              )
                            : Icon(
                                UserProfilePrefs
                                    .avatarIcons[_profileIconIndex],
                                size: 22,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onPrimaryContainer,
                              ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ExpressiveButtonRow(
                    height: 44,
                    leftFlex: 1.35,
                    rightFlex: 0.72,
                    left: SquishyButtonParams(
                      icon: const Icon(Icons.album_rounded, size: 18),
                      label: const Text('Releases'),
                      backgroundColor:
                          Theme.of(context).colorScheme.surfaceContainerHigh,
                      foregroundColor: Theme.of(context).colorScheme.onSurface,
                      onTap: () => pushMaterialPage(
                          context, const LatestReleasesPage()),
                    ),
                    right: SquishyButtonParams(
                      icon: const Icon(Icons.history_rounded, size: 19),
                      backgroundColor:
                          Theme.of(context).colorScheme.surfaceContainerHigh,
                      foregroundColor: Theme.of(context).colorScheme.onSurface,
                      onTap: () =>
                          pushMaterialPage(context, const RecentsPage()),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 108,
                  height: 44,
                  child: SquishyActionButton(
                    height: 44,
                    icon: const Icon(Icons.shuffle_rounded, size: 18),
                    label: const Text('Shuffle'),
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    onTap: () {
                      final audioService = context.read<AudioPlayerService>();
                      final offline = audioService.getPlaylistSongs('offline');
                      if (offline.isNotEmpty) {
                        audioService.playPlaylistShuffled('offline');
                      } else {
                        pushMaterialPage(
                          context,
                          const PlaylistPage(
                            playlistId: 'liked',
                            title: 'Liked Songs',
                            icon: Icons.favorite,
                            allowReorder: true,
                          ),
                        );
                      }
                    },
                  ),
                ),
              ],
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
              SizedBox(height: MediaQuery.of(context).padding.bottom + 16.0),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSectionCard({
    required String title,
    Widget? trailing,
    required Widget child,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
          child: Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: scheme.onSurface,
                  letterSpacing: -0.3,
                ),
              ),
              const Spacer(),
              if (trailing != null) trailing,
            ],
          ),
        ),
        child,
      ],
    );
  }

  Future<void> _openProfileDrawer() async {
    final scheme = Theme.of(context).colorScheme;
    final drawerWidth =
        (MediaQuery.sizeOf(context).width * 0.80).clamp(260.0, 320.0);

    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierLabel: 'Profile menu',
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      pageBuilder: (dialogCtx, _, __) {
        return _ProfileDrawerOverlay(
          drawerWidth: drawerWidth,
          scheme: scheme,
          profileName: _profileName,
          profileAvatarPath: _profileAvatarPath,
          profileIconIndex: _profileIconIndex,
          onOpenProfile: () async {
            await Navigator.of(context).push(
              PageRouteBuilder(
                pageBuilder: (_, __, ___) =>
                    const RepaintBoundary(child: ProfilePage()),
                transitionDuration: const Duration(milliseconds: 250),
                reverseTransitionDuration: const Duration(milliseconds: 200),
                transitionsBuilder: (_, animation, __, child) {
                  return SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(1.0, 0.0),
                      end: Offset.zero,
                    ).animate(CurvedAnimation(
                      parent: animation,
                      curve: Curves.easeOutCubic,
                    )),
                    child: child,
                  );
                },
              ),
            );
            _loadUserProfile();
          },
          onOpenWrapped: () => pushMaterialPage(context, const WrappedPage()),
          onOpenHistory: () => pushMaterialPage(context, const RecentsPage()),
          onOpenReleases: () =>
              pushMaterialPage(context, const LatestReleasesPage()),
        );
      },
    );
  }

  Widget _buildSection(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurface,
          letterSpacing: -0.3,
        ),
      ),
    );
  }

  Widget _buildHeaderAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool isPrimary = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Tooltip(
        message: tooltip,
        child: SizedBox(
          width: 44,
          height: 44,
          child: SquishyActionButton(
            height: 44,
            icon: Icon(icon, size: 21),
            backgroundColor:
                isPrimary ? scheme.primary : scheme.surfaceContainerHigh,
            foregroundColor: isPrimary ? scheme.onPrimary : scheme.onSurface,
            onTap: onTap,
          ),
        ),
      ),
    );
  }

  // --- For You Row (Wide Matte M3E Cards for Playlists, no duplicates) ---
  Widget _buildForYouRow() {
    final audioService = context.watch<AudioPlayerService>();
    final customPlaylists = audioService.customPlaylists;
    final scheme = Theme.of(context).colorScheme;

    final items = <({
      String title,
      String subtitle,
      IconData icon,
      Color bg,
      Color fg,
      String? imagePath,
      VoidCallback onTap,
    })>[];

    final containerPairs = [
      (scheme.primaryContainer, scheme.onPrimaryContainer),
      (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      (scheme.secondaryContainer, scheme.onSecondaryContainer),
    ];

    for (int i = 0; i < customPlaylists.length; i++) {
      final playlist = customPlaylists[i];
      final songs = audioService.getPlaylistSongs(playlist.id);
      if (songs.isEmpty) continue;
      final (bg, fg) = containerPairs[i % containerPairs.length];

      items.add((
        title: playlist.name,
        subtitle: '${songs.length} song${songs.length == 1 ? '' : 's'}',
        icon: Icons.queue_music_rounded,
        bg: bg,
        fg: fg,
        imagePath: playlist.artworkPath,
        onTap: () => pushMaterialPage(
          context,
          PlaylistPage(
            playlistId: playlist.id,
            title: playlist.name,
            icon: Icons.queue_music,
            allowReorder: true,
          ),
        ),
      ));
    }

    if (items.isEmpty) {
      return const SizedBox.shrink();
    }
    return _buildSectionCard(
      title: 'For You',
      child: SizedBox(
          height: 82,
          child: ListView.separated(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            scrollDirection: Axis.horizontal,
            itemCount: items.length > 10 ? 10 : items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final item = items[index];
              return SizedBox(
                width: 224,
                child: Material(
                  color: item.bg,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: item.onTap,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: item.imagePath != null &&
                                    item.imagePath!.isNotEmpty
                                ? Image.file(
                                    File(item.imagePath!),
                                    width: 54,
                                    height: 54,
                                    cacheWidth: 160,
                                    cacheHeight: 160,
                                    filterQuality: FilterQuality.low,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Container(
                                      width: 54,
                                      height: 54,
                                      color: item.fg.withValues(alpha: 0.14),
                                      child: Icon(item.icon,
                                          color: item.fg, size: 26),
                                    ),
                                  )
                                : Container(
                                    width: 54,
                                    height: 54,
                                    color: item.fg.withValues(alpha: 0.14),
                                    child: Icon(item.icon,
                                        color: item.fg, size: 26),
                                  ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: item.fg,
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  item.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: item.fg.withValues(alpha: 0.8),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
    );
  }

  // --- Recently Played Row (Large Edge-to-Edge Music Cards) ---
  Widget _buildRecentlyPlayedRow() {
    final metrics = _homeTileMetrics(context, scale: 1.18);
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

    // Helper: keep tonal colors vivid & high-contrast instead of darkening into mud
    Color themedColor(Color raw) =>
        Color.lerp(raw, primary, 0.20) ?? raw;
    // Helper: gradient end — rich tonal shift
    Color gradientEnd(Color base) {
      return Color.lerp(base, tertiaryContainer, 0.45) ?? base;
    }

    return _buildSectionCard(
      title: 'Recently Played',
      child: SizedBox(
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
                fallbackBgColor = scheme.surfaceContainerHigh;
              } else {
                fallbackIcon = Icons.music_note_rounded;
                fallbackBgColor = tertiaryContainer;
              }
              final fallbackIconColor = fallbackBgColor == scheme.surfaceContainerHigh
                  ? primary
                  : (fallbackBgColor.computeLuminance() > 0.5
                      ? Colors.black
                      : Colors.white);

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
                          fadeInDuration: Duration.zero,
                          fadeOutDuration: Duration.zero,
                          placeholder: (_, __) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            color: Theme.of(context).colorScheme.surfaceContainerHigh,
                          ),
                          errorWidget: (_, __, ___) => Container(
                            height: metrics.tileImageSize,
                            width: metrics.tileImageSize,
                            color: fallbackBgColor,
                            child: Icon(fallbackIcon,
                                color: fallbackIconColor, size: 52),
                          ),
                        )
                      : Container(
                          height: metrics.tileImageSize,
                          width: metrics.tileImageSize,
                          color: fallbackBgColor,
                          child: Icon(fallbackIcon,
                              color: fallbackIconColor, size: 52),
                        );
                } else {
                  final artFile = File(effectiveArtwork);
                  // Avoid synchronous existsSync() on the UI thread.
                  // Image.file loads asynchronously; errorBuilder handles missing files.
                  artworkWidget = Image.file(
                      artFile,
                      height: metrics.tileImageSize,
                      width: metrics.tileImageSize,
                      cacheWidth: 300,
                      cacheHeight: 300,
                      filterQuality: FilterQuality.low,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        height: metrics.tileImageSize,
                        width: metrics.tileImageSize,
                        color: fallbackBgColor,
                        child: Icon(fallbackIcon,
                            color: fallbackIconColor, size: 52),
                      ),
                    );
                }
              } else {
                artworkWidget = Container(
                  height: metrics.tileImageSize,
                  width: metrics.tileImageSize,
                  color: fallbackBgColor,
                  child: Icon(fallbackIcon,
                      color: fallbackIconColor, size: 52),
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
                              : (item.type == 'radio' ? 26.0 : 18.0),
                        ),
                        child: artworkWidget,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        item.id == 'offline' ? 'Offline' : item.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                          height: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (item.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          item.subtitle,
                          style: TextStyle(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                            fontSize: 13,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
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
            memCacheWidth: 200,
            memCacheHeight: 200,
            filterQuality: FilterQuality.low,
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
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
        // No existsSync() — Image.file loads asynchronously;
        // missing files are handled by errorBuilder without blocking the UI thread.
        return Image.file(
          file,
          width: size,
          height: size,
          cacheWidth: 200,
          cacheHeight: 200,
          filterQuality: FilterQuality.low,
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

class _ProfileDrawerOverlay extends StatefulWidget {
  final double drawerWidth;
  final ColorScheme scheme;
  final String profileName;
  final String? profileAvatarPath;
  final int profileIconIndex;
  final Future<void> Function() onOpenProfile;
  final VoidCallback onOpenWrapped;
  final VoidCallback onOpenHistory;
  final VoidCallback onOpenReleases;

  const _ProfileDrawerOverlay({
    required this.drawerWidth,
    required this.scheme,
    required this.profileName,
    required this.profileAvatarPath,
    required this.profileIconIndex,
    required this.onOpenProfile,
    required this.onOpenWrapped,
    required this.onOpenHistory,
    required this.onOpenReleases,
  });

  @override
  State<_ProfileDrawerOverlay> createState() => _ProfileDrawerOverlayState();
}

class _ProfileDrawerOverlayState extends State<_ProfileDrawerOverlay>
    with SingleTickerProviderStateMixin {
  // M3E expressive spatial spring
  static const SpringDescription _m3eSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 32.0,
  );

  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 0.0,
    lowerBound: 0.0,
    upperBound: 1.0,
  );
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _animateTo(1.0);
  }

  void _animateTo(double target, {double velocity = 0.0, bool popOnDone = false}) {
    final sim = SpringSimulation(
      _m3eSpring,
      _controller.value,
      target,
      velocity,
    );
    _controller.animateWith(sim).whenComplete(() {
      if (popOnDone && mounted) {
        Navigator.of(context).pop();
      }
    });
  }

  Future<void> _close({double velocity = 0.0}) async {
    if (_closing) return;
    _closing = true;
    _animateTo(0.0, velocity: velocity, popOnDone: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _menuItem({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    final scheme = widget.scheme;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          Navigator.of(context).pop();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Icon(icon, color: scheme.onSurfaceVariant, size: 22),
              const SizedBox(width: 14),
              Text(
                title,
                style: TextStyle(
                  color: scheme.onSurface,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (details) {
        if (_closing) return;
        final deltaFraction = details.delta.dx / widget.drawerWidth;
        _controller.value = (_controller.value + deltaFraction).clamp(0.0, 1.0);
      },
      onHorizontalDragEnd: (details) {
        if (_closing) return;
        final vx = details.velocity.pixelsPerSecond.dx / widget.drawerWidth;
        if (vx < -1.2 || _controller.value < 0.65) {
          _close(velocity: vx);
        } else {
          _animateTo(1.0, velocity: vx);
        }
      },
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final progress = _controller.value.clamp(0.0, 1.0);
          return Stack(
            children: [
              GestureDetector(
                onTap: _close,
                child: Container(
                  color: Colors.black.withValues(alpha: 0.55 * progress),
                ),
              ),
              Transform.translate(
                offset: Offset((progress - 1.0) * widget.drawerWidth, 0),
                child: child,
              ),
            ],
          );
        },
        child: Align(
          alignment: Alignment.centerLeft,
          child: Material(
            color: scheme.surface,
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(24),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: widget.drawerWidth,
              height: double.infinity,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Material(
                        color: scheme.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(20),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onOpenProfile();
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: scheme.primaryContainer,
                                    shape: BoxShape.circle,
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: (widget.profileAvatarPath != null &&
                                          widget.profileAvatarPath!.isNotEmpty)
                                      ? Image.file(
                                          File(widget.profileAvatarPath!),
                                          width: 48,
                                          height: 48,
                                          cacheWidth: 144,
                                          cacheHeight: 144,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, __, ___) => Icon(
                                            UserProfilePrefs.avatarIcons[
                                                widget.profileIconIndex],
                                            size: 24,
                                            color: scheme.onPrimaryContainer,
                                          ),
                                        )
                                      : Icon(
                                          UserProfilePrefs.avatarIcons[
                                              widget.profileIconIndex],
                                          size: 24,
                                          color: scheme.onPrimaryContainer,
                                        ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.profileName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: scheme.onSurface,
                                          fontSize: 17,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Customize profile',
                                        style: TextStyle(
                                          color: scheme.onSurfaceVariant,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      _menuItem(
                        icon: Icons.insights_rounded,
                        title: 'Rewind',
                        onTap: widget.onOpenWrapped,
                      ),
                      _menuItem(
                        icon: Icons.history_rounded,
                        title: 'History',
                        onTap: widget.onOpenHistory,
                      ),
                      _menuItem(
                        icon: Icons.album_rounded,
                        title: 'Latest releases',
                        onTap: widget.onOpenReleases,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
