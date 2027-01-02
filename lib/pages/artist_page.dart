import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:material3_expressive_loading_indicator/material3_expressive_loading_indicator.dart';
import 'package:provider/provider.dart';
import '../models/settings_model.dart';
import '../services/audio_service.dart';
import '../services/song_metadata_cache.dart';
import '../services/itunes_service.dart';
import '../services/playlist_handler.dart';
import '../services/metadata_service.dart';
import '../widgets/create_playlist_dialog.dart';
import '../models/song.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../widgets/voxel_toast.dart';
import '../widgets/applyable_metadata_item.dart';
import '../widgets/song_menu_sheet.dart';
import '../widgets/edit_metadata_sheet.dart';
import '../widgets/player_theme_wrapper.dart';
import '../widgets/squishy_action_button.dart';
import '../utils/m3e_scroll_behavior.dart';
import 'dart:typed_data';
import 'dart:io';
import 'dart:ui' show ImageFilter;

class ArtistPage extends StatefulWidget {
  final String artistName;
  final List<File> songs;
  final String? artistArtwork;
  final ITunesArtist? initialArtistInfo;

  const ArtistPage({
    super.key,
    required this.artistName,
    required this.songs,
    this.artistArtwork,
    this.initialArtistInfo,
  });

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  final SongMetadataCache _metadataCache = SongMetadataCache();
  final ITunesService _itunesService = ITunesService();
  final MetadataService _metadataService = MetadataService();
  final ScrollController _scrollController = ScrollController();

  ITunesArtist? _artistInfo;
  List<ITunesAlbum> _albums = [];
  bool _isLoadingAlbums = true;

  String? _cachedArtistImagePath;
  bool _ignoreWidgetArtwork = false;
  int _heroImageVersion = 0;
  int _portraitRequestToken = 0;

  @override
  void initState() {
    super.initState();
    _metadataCache.initialize();
    final cachedArtist = (widget.songs.isEmpty && widget.initialArtistInfo != null)
        ? widget.initialArtistInfo
        : _itunesService.getCachedArtistSync(widget.artistName);
    if (cachedArtist != null) {
      _artistInfo = cachedArtist;
      final cachedAlbums =
          _itunesService.getCachedAlbumsSync(cachedArtist.artistId);
      if (cachedAlbums != null) {
        _albums = cachedAlbums.take(8).toList();
        _isLoadingAlbums = false;
      }
    }
    _loadCachedArtistImage();
    _fetchArtistInfo();
  }

  Future<void> _loadCachedArtistImage() async {
    final cacheDir = await getApplicationDocumentsDirectory();
    final prefs = await SharedPreferences.getInstance();
    final safeName = widget.artistName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    final customPath = prefs.getString('artist_img_path_$safeName');
    final filePath = (customPath != null && customPath.isNotEmpty)
        ? customPath
        : '${cacheDir.path}/artist_img_$safeName.jpg';
    final file = File(filePath);
    if (await file.exists() && mounted) {
      setState(() {
        _cachedArtistImagePath = filePath;
      });
    }
  }

  Future<void> _fetchArtistInfo() async {
    try {
      final trackTitles = <String>[];
      final albumNames = <String>[];
      final rawArtistCredits = <String>[];
      final seenAlbums = <String>{};
      final seenCredits = <String>{};
      for (final file in widget.songs) {
        final song = _metadataCache.createSongFromFile(file);
        if (song.title.isNotEmpty && trackTitles.length < 6) {
          trackTitles.add(song.title);
        }
        final rawArtist = song.artist.trim();
        if (rawArtist.isNotEmpty &&
            rawArtist.toLowerCase() != 'unknown artist' &&
            seenCredits.add(rawArtist.toLowerCase())) {
          rawArtistCredits.add(rawArtist);
        }
        final album = song.album.trim();
        if (album.isNotEmpty &&
            album.toLowerCase() != 'unknown album' &&
            seenAlbums.add(album.toLowerCase())) {
          albumNames.add(album);
        }
      }

      // Run iTunes artist resolution and portrait fetching in parallel
      final artistFuture = (widget.songs.isEmpty &&
              widget.initialArtistInfo != null &&
              widget.initialArtistInfo!.artistId != 0)
          ? Future.value(widget.initialArtistInfo)
          : _itunesService.resolveArtistForLibrary(
              artistName: widget.artistName,
              trackTitles: trackTitles,
              albumNames: albumNames,
              rawArtistCredits: rawArtistCredits,
            );

      final cacheDirFuture = getApplicationDocumentsDirectory();
      final prefsFuture = SharedPreferences.getInstance();

      final artistInfo = await artistFuture;
      final cacheDir = await cacheDirFuture;
      final prefs = await prefsFuture;

      List<ITunesAlbum> albums = const [];
      if (artistInfo != null && artistInfo.artistId != 0) {
        albums = await _itunesService.getArtistAlbumArtworks(
          artistId: artistInfo.artistId,
          limit: 8,
        );
      }
      if (mounted) {
        setState(() {
          _artistInfo = artistInfo;
          _albums = albums;
          _isLoadingAlbums = false;
        });
      }

      final safeName =
          widget.artistName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      final filePath = '${cacheDir.path}/artist_img_$safeName.jpg';
      final verifiedKey = 'artist_img_v18_$safeName';
      final isVerified = prefs.getBool(verifiedKey) ?? false;
      final fileExists = await File(filePath).exists();

      if (!isVerified || !fileExists) {
        // 1. Priority: verified Deezer (track contributors / discography) or MusicBrainz/Wikipedia
        String? imageUrl = await _itunesService.fetchArtistPortraitUrl(
          artistName: widget.artistName,
          artistLinkUrl: artistInfo?.artistLinkUrl ?? '',
          trackTitles: trackTitles,
          albumNames: albumNames,
          rawArtistCredits: rawArtistCredits,
          verifiedAlbums: albums.map((a) => a.albumName).toList(),
        );
        // 2. Fallback: artwork of one of the artist's Featured In releases
        if ((imageUrl == null || imageUrl.isEmpty) && albums.isNotEmpty) {
          final featuredWithArt = albums.firstWhere(
            (a) => a.artworkUrl.isNotEmpty,
            orElse: () => albums.first,
          );
          if (featuredWithArt.artworkUrl.isNotEmpty) {
            imageUrl = featuredWithArt.artworkUrl;
          }
        }

        if (imageUrl != null && imageUrl.isNotEmpty) {
          try {
            final resp = await http.get(Uri.parse(imageUrl));
            if (resp.statusCode >= 200 &&
                resp.statusCode < 300 &&
                resp.bodyBytes.isNotEmpty) {
              await File(filePath).writeAsBytes(resp.bodyBytes);
              PaintingBinding.instance.imageCache.evict(FileImage(File(filePath)));
              await prefs.setBool(verifiedKey, true);
              _metadataCache.notifyArtworkUpdated(filePath);
              if (mounted) {
                setState(() {
                  _cachedArtistImagePath = filePath;
                });
              }
            }
          } catch (_) {}
        } else {
          // 3. Final fallback: artwork of the song in the user's library
          if (fileExists) {
            try {
              await File(filePath).delete();
            } catch (_) {}
          }
          await prefs.setBool(verifiedKey, true);
          _metadataCache.notifyArtworkUpdated(filePath);
          if (mounted) {
            setState(() {
              _cachedArtistImagePath = null;
            });
          }
        }
      }
    } catch (e) {
      if (mounted) setState(() => _isLoadingAlbums = false);
    }
  }

  bool _isMiniPlayerActive(AudioPlayerService audioService) {
    final seqState = audioService.player.sequenceState;
    return seqState?.sequence.isNotEmpty ?? false;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Widget _buildHeroArtworkFallback() {
    final passedArt = _ignoreWidgetArtwork ? null : widget.artistArtwork;
    if (passedArt != null && passedArt.isNotEmpty) {
      if (passedArt.startsWith('http://') || passedArt.startsWith('https://')) {
        return CachedNetworkImage(
          imageUrl: passedArt,
          fit: BoxFit.cover,
          placeholder: (context, url) => Container(color: Colors.grey[900]),
          errorWidget: (_, __, ___) => _buildAlbumArtworkFallback(),
        );
      }
      return Image.file(
        File(passedArt),
        cacheWidth: 600,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _buildAlbumArtworkFallback(),
      );
    }
    return _buildAlbumArtworkFallback();
  }

  Widget _buildAlbumArtworkFallback() {
    if (_albums.isEmpty || _albums.first.artworkUrl.isEmpty) {
      return const SizedBox();
    }
    final url = _albums.first.artworkUrl;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return CachedNetworkImage(
        imageUrl: url,
        fit: BoxFit.cover,
        placeholder: (context, url) => Container(color: Colors.grey[900]),
        errorWidget: (_, __, ___) => const SizedBox(),
      );
    }
    return Image.file(
      File(url),
      cacheWidth: 600,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => const SizedBox(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();

    return PlayerThemeWrapper(
      artPath: widget.artistArtwork,
      builder: (context, colorScheme, extractedColor) {
        return Theme(
          data: Theme.of(context).copyWith(colorScheme: colorScheme),
          child: Builder(
            builder: (context) {
              return Scaffold(
                backgroundColor: colorScheme.surface,
      extendBodyBehindAppBar: true,
      appBar: ScrollFadeAppBar(
        controller: _scrollController,
        backgroundColor: Theme.of(context).colorScheme.surface,
        preferredSize: const Size.fromHeight(kToolbarHeight + 12),
        child: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
          toolbarHeight: kToolbarHeight + 12,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ),
      body: CustomScrollView(
        controller: _scrollController,
        cacheExtent: 600.0,
        slivers: [
          // Large hero header
          SliverAppBar(
            primary: false,
            toolbarHeight: 0,
            automaticallyImplyLeading: false,
            expandedHeight: 400,
            stretch: true,
            backgroundColor: Colors.transparent,
            elevation: 0,
            flexibleSpace: FlexibleSpaceBar(
              collapseMode: CollapseMode.pin,
              stretchModes: const [StretchMode.zoomBackground],
              background: Stack(
                fit: StackFit.expand,
                children: [
                  // Background image with gradient
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.grey[900]!,
                          Colors.black,
                        ],
                      ),
                    ),
                    child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_cachedArtistImagePath != null &&
                          _cachedArtistImagePath!.isNotEmpty)
                        Image.file(
                          File(_cachedArtistImagePath!),
                          key: ValueKey('$_cachedArtistImagePath#$_heroImageVersion'),
                          cacheWidth: 600,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              _buildHeroArtworkFallback(),
                        )
                      else
                        _buildHeroArtworkFallback(),

                      // Subtle feathered blur over the lower edge so artwork melts seamlessly
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 180,
                        child: ShaderMask(
                          blendMode: BlendMode.dstIn,
                          shaderCallback: (rect) => const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: [0.0, 0.55, 1.0],
                            colors: [
                              Colors.transparent,
                              Colors.white,
                              Colors.white,
                            ],
                          ).createShader(rect),
                          child: ClipRect(
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                              child: const ColoredBox(color: Colors.transparent),
                            ),
                          ),
                        ),
                      ),

                      // Gradient overlay melting seamlessly into the page surface
                      Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0.0, 0.45, 0.78, 1.0],
                            colors: [
                              Colors.black.withValues(alpha: 0.12),
                              colorScheme.surface.withValues(alpha: 0.25),
                              colorScheme.surface.withValues(alpha: 0.85),
                              colorScheme.surface,
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Artist name at bottom
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: 24,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.artistName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 48,
                          fontWeight: FontWeight.w900,
                          height: 1.0,
                          letterSpacing: -1,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          if (_artistInfo?.primaryGenre.isNotEmpty ??
                              false) ...[
                            Text(
                              _artistInfo!.primaryGenre,
                              style: TextStyle(
                                color: Colors.grey[400],
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              ' • ',
                              style: TextStyle(color: Colors.grey[600]),
                            ),
                          ],
                          Text(
                            widget.songs.isEmpty
                                ? 'Not in your library'
                                : '${widget.songs.length} ${widget.songs.length == 1 ? 'song' : 'songs'}',
                            style: TextStyle(
                              color: widget.songs.isEmpty
                                  ? Colors.grey[600]
                                  : Colors.grey[400],
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            ),
          ),

          // Play button + merged squishy Shuffle / Follow expressive row
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Builder(
                builder: (context) {
                  final settings = context.watch<SettingsModel>();
                  final isFollowed = settings.isArtistFollowed(widget.artistName);
                  final scheme = Theme.of(context).colorScheme;
                  final followBg = isFollowed
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest.withValues(alpha: 0.75);
                  final followFg = isFollowed
                      ? scheme.onPrimaryContainer
                      : scheme.onSurface;

                  if (widget.songs.isEmpty) {
                    return Row(
                      children: [
                        SizedBox(
                          width: 124,
                          child: SquishyActionButton(
                            height: 44,
                            backgroundColor: followBg,
                            foregroundColor: followFg,
                            icon: Icon(
                              isFollowed ? Icons.check_rounded : Icons.add_rounded,
                              size: 18,
                            ),
                            label: Text(isFollowed ? 'Following' : 'Follow'),
                            onTap: () => settings.toggleFollowArtist(widget.artistName),
                          ),
                        ),
                      ],
                    );
                  }

                  return Row(
                    children: [
                      // Large circular play button
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          icon: Icon(
                            Icons.play_arrow_rounded,
                            size: 32,
                            color: scheme.onPrimary,
                          ),
                          onPressed: () {
                            audioService.playFiles(
                              widget.songs,
                              artistName: widget.artistName,
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 14),
                      // Merged squishy Shuffle + Follow button group (Follow side larger)
                      SizedBox(
                        width: 210,
                        child: ExpressiveButtonRow(
                          height: 46,
                          leftFlex: 1.0,
                          rightFlex: 1.9,
                          left: SquishyButtonParams(
                            backgroundColor: scheme.surfaceContainerHighest
                                .withValues(alpha: 0.75),
                            foregroundColor: scheme.onSurface,
                            icon: const Icon(Icons.shuffle_rounded, size: 22),
                            onTap: () {
                              final shuffledSongs = List<File>.from(widget.songs)
                                ..shuffle();
                              audioService.playFiles(
                                shuffledSongs,
                                artistName: widget.artistName,
                                shuffled: true,
                                unshuffledOrder: widget.songs,
                              );
                            },
                          ),
                          right: SquishyButtonParams(
                            backgroundColor: followBg,
                            foregroundColor: followFg,
                            icon: Icon(
                              isFollowed ? Icons.check_rounded : Icons.add_rounded,
                              size: 19,
                            ),
                            label: Text(isFollowed ? 'Following' : 'Follow'),
                            onTap: () => settings.toggleFollowArtist(widget.artistName),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),

          // Songs section — only shown when songs are in library
          if (widget.songs.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: const Text(
                  'Songs',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            SliverList.builder(
              itemCount: widget.songs.length > 5 ? 5 : widget.songs.length,
              itemBuilder: (context, index) {
                final file = widget.songs[index];
                final song = _metadataCache.createSongFromFile(file);
                final isCurrentPlaying = !audioService.isRadioPlaying &&
                    audioService.currentTrack?.id == file.path;

                return InkWell(
                  onTap: () {
                    audioService.playFileInContext(file, widget.songs, artistName: widget.artistName);
                  },
                  onLongPress: () {
                    final settings = Provider.of<SettingsModel>(context, listen: false);
                    if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
                      HapticFeedback.mediumImpact();
                    }
                    _showSongOptionsSheet(file);
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(
                        left: 24, right: 0, top: 6, bottom: 6),
                    child: Row(
                      children: [
                        // Album art
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: song.albumArt.isNotEmpty
                              ? Image.file(
                                  File(song.albumArt),
                                  width: 48,
                                  height: 48,
                                  cacheWidth: 144,
                                  cacheHeight: 144,
                                  filterQuality: FilterQuality.low,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      _buildDefaultAlbumArt(48),
                                )
                              : _buildDefaultAlbumArt(48),
                        ),
                        const SizedBox(width: 16),
                        // Song info
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                song.title,
                                style: TextStyle(
                                  color: isCurrentPlaying
                                      ? Theme.of(context).colorScheme.primary
                                      : Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w400,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                song.artist.isNotEmpty
                                    ? song.artist
                                    : widget.artistName,
                                style: TextStyle(
                                  color: Colors.grey[500],
                                  fontSize: 13,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        // More options
                        IconButton(
                          icon: Icon(
                            Icons.more_vert,
                            color: Colors.grey[400],
                          ),
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 40, minHeight: 40),
                          onPressed: () {
                            _showSongOptionsSheet(file);
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],

          // Featured In section
          if (_isLoadingAlbums || _albums.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                child: Text(
                  'Featured In',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 4,
                  mainAxisSpacing: 4,
                  childAspectRatio: 0.72,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    // Show skeleton cards while loading
                    if (_isLoadingAlbums) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: const _ShimmerBox(),
                            ),
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: _ShimmerBox(
                              height: 12,
                              width: (index % 3 == 0)
                                  ? 120.0
                                  : (index % 3 == 1)
                                      ? 90.0
                                      : 105.0,
                            ),
                          ),
                          const SizedBox(height: 4),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: _ShimmerBox(
                              height: 10,
                              width: (index % 2 == 0) ? 70.0 : 55.0,
                            ),
                          ),
                        ],
                      );
                    }

                    final album = _albums[index];
                    return InkWell(
                      onTap: () {
                        final miniPlayerHeight =
                            _isMiniPlayerActive(audioService) ? 70.0 : 0.0;
                        final bottomPad =
                            MediaQuery.of(context).padding.bottom +
                                kBottomNavigationBarHeight +
                                miniPlayerHeight;
                        VoxelToast.show(
                          context,
                          'This album is not in your library',
                        );
                      },
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: AspectRatio(
                              aspectRatio: 1,
                              child: (album.artworkUrl.startsWith('http://') || album.artworkUrl.startsWith('https://'))
                                  ? CachedNetworkImage(
                                      imageUrl: album.artworkUrl,
                                      fit: BoxFit.cover,
                                      memCacheWidth: 300,
                                      memCacheHeight: 300,
                                      placeholder: (context, url) =>
                                          const _ShimmerBox(),
                                      errorWidget: (_, __, ___) => Container(
                                        color: Colors.grey[900],
                                        child: Center(
                                          child: Icon(
                                            Icons.album,
                                            color: Colors.grey[700],
                                            size: 48,
                                          ),
                                        ),
                                      ),
                                    )
                                  : Image.file(
                                      File(album.artworkUrl),
                                      cacheWidth: 300,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                        color: Colors.grey[900],
                                        child: Center(
                                          child: Icon(
                                            Icons.album,
                                            color: Colors.grey[700],
                                            size: 48,
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            album.albumName,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    );
                  },
                  childCount: _isLoadingAlbums
                      ? 4
                      : (_albums.length > 6 ? 6 : _albums.length),
                ),
              ),
            ),
          ],

          // All songs section (if more than 5)
          if (widget.songs.length > 5) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                child: Text(
                  'All Songs',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
            SliverFixedExtentList.builder(
              itemExtent: 64.0,
              itemCount: widget.songs.length,
              itemBuilder: (context, index) {
                final file = widget.songs[index];
                final song = _metadataCache.createSongFromFile(file);
                final isCurrentPlaying = !audioService.isRadioPlaying &&
                    audioService.currentTrack?.id == file.path;

                return RepaintBoundary(
                  child: InkWell(
                  onTap: () {
                    audioService.playFileInContext(file, widget.songs, artistName: widget.artistName);
                  },
                  onLongPress: () {
                    final settings = Provider.of<SettingsModel>(context, listen: false);
                    if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
                      HapticFeedback.mediumImpact();
                    }
                    _showSongOptionsSheet(file);
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(
                        left: 24, right: 0, top: 8, bottom: 8),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: song.albumArt.isNotEmpty
                              ? Image.file(
                                  File(song.albumArt),
                                  width: 48,
                                  height: 48,
                                  cacheWidth: 144,
                                  cacheHeight: 144,
                                  filterQuality: FilterQuality.low,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      _buildDefaultAlbumArt(48),
                                )
                              : _buildDefaultAlbumArt(48),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                song.title,
                                style: TextStyle(
                                  color: isCurrentPlaying
                                      ? Theme.of(context).colorScheme.primary
                                      : Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w400,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                song.album.isNotEmpty
                                    ? song.album
                                    : 'Unknown Album',
                                style: TextStyle(
                                  color: Colors.grey[500],
                                  fontSize: 14,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.more_vert,
                            color: Colors.grey[400],
                          ),
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints(minWidth: 40, minHeight: 40),
                          onPressed: () {
                            _showSongOptionsSheet(file);
                          },
                        ),
                      ],
                    ),
                  ),
                  ),
                );
              },
            ),
          ],

          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
              child: Center(
                child: Material(
                  color: Colors.white.withValues(alpha: 0.045),
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.07),
                      width: 0.85,
                    ),
                  ),
                  child: InkWell(
                    onTap: _showWrongArtistSheet,
                    customBorder: const StadiumBorder(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.flag_outlined,
                            size: 13.5,
                            color: Colors.grey[400],
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Not the right artist?',
                            style: TextStyle(
                              color: Colors.grey[400],
                              fontSize: 12,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          SliverToBoxAdapter(
            child: SizedBox(
              height: MediaQuery.of(context).padding.bottom + 16.0,
            ),
          ),
        ],
      ),
    );
  }),
        );
      },
    );
  }

  void _evictHeroImageCache(File file) {
    final provider = FileImage(file);
    PaintingBinding.instance.imageCache.evict(provider);
    PaintingBinding.instance.imageCache
        .evict(ResizeImage(provider, width: 600));
  }

  Future<void> _deleteCachedArtistImage() async {
    try {
      final cacheDir = await getApplicationDocumentsDirectory();
      final prefs = await SharedPreferences.getInstance();
      final safeName = widget.artistName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      final paths = <String>{
        '${cacheDir.path}/artist_img_$safeName.jpg',
        if (prefs.getString('artist_img_path_$safeName') != null)
          prefs.getString('artist_img_path_$safeName')!,
        if (_cachedArtistImagePath != null) _cachedArtistImagePath!,
      };
      final overridePrefix = 'artist_img_${safeName}_';
      await for (final entity in cacheDir.list(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (name.startsWith(overridePrefix) && name.endsWith('.jpg')) {
          final suffix = name.substring(overridePrefix.length, name.length - 4);
          if (RegExp(r'^\d+$').hasMatch(suffix)) {
            paths.add(entity.path);
          }
        }
      }
      for (final p in paths) {
        if (p.isEmpty) continue;
        final file = File(p);
        _evictHeroImageCache(file);
        if (await file.exists()) {
          await file.delete();
        }
        _metadataCache.notifyArtworkUpdated(p);
      }
      await prefs.remove('artist_img_v18_$safeName');
      await prefs.remove('artist_img_path_$safeName');
    } catch (_) {}
  }

  Future<void> _refreshArtistPortrait(
    ITunesArtist candidate,
    List<ITunesAlbum> albums,
    int token,
  ) async {
    try {
      final cacheDir = await getApplicationDocumentsDirectory();
      final prefs = await SharedPreferences.getInstance();
      final safeName = widget.artistName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      final verifiedKey = 'artist_img_v18_$safeName';
      final pathKey = 'artist_img_path_$safeName';

      String? imageUrl = await _itunesService.fetchArtistPortraitUrl(
        artistName: candidate.artistName,
        artistLinkUrl: candidate.artistLinkUrl,
        verifiedAlbums: albums.map((a) => a.albumName).toList(),
      );
      if (!mounted || token != _portraitRequestToken) return;

      if ((imageUrl == null || imageUrl.isEmpty) && albums.isNotEmpty) {
        final featuredWithArt = albums.firstWhere(
          (a) => a.artworkUrl.isNotEmpty,
          orElse: () => albums.first,
        );
        if (featuredWithArt.artworkUrl.isNotEmpty) {
          imageUrl = featuredWithArt.artworkUrl;
        }
      }
      if (imageUrl != null && imageUrl.isNotEmpty) {
        final resp = await http.get(Uri.parse(imageUrl));
        if (!mounted || token != _portraitRequestToken) return;
        if (resp.statusCode >= 200 &&
            resp.statusCode < 300 &&
            resp.bodyBytes.isNotEmpty) {
          // Use a unique filename so both Flutter's ImageCache and
          // PlayerThemeWrapper's LRU color cache immediately update.
          final newFilePath =
              '${cacheDir.path}/artist_img_${safeName}_${DateTime.now().millisecondsSinceEpoch}.jpg';
          final newFile = File(newFilePath);
          await newFile.writeAsBytes(resp.bodyBytes);
          await prefs.setString(pathKey, newFilePath);
          await prefs.setBool(verifiedKey, true);
          _metadataCache.notifyArtworkUpdated(newFilePath);
          if (mounted && token == _portraitRequestToken) {
            setState(() {
              _cachedArtistImagePath = newFilePath;
              _ignoreWidgetArtwork = false;
              _heroImageVersion++;
            });
          }
        }
      }
    } catch (_) {}
  }

  void _showWrongArtistSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => _WrongArtistSheet(
        artistName: widget.artistName,
        currentArtistId: _artistInfo?.artistId,
        itunesService: _itunesService,
        onSelect: (candidate) async {
          final token = ++_portraitRequestToken;
          Navigator.pop(sheetCtx);
          _itunesService.setCachedArtistOverride(
            widget.artistName,
            candidate,
          );
          await _deleteCachedArtistImage();
          if (!mounted || token != _portraitRequestToken) return;
          setState(() {
            _artistInfo = candidate;
            _albums = [];
            _isLoadingAlbums = true;
            _cachedArtistImagePath = null;
            _ignoreWidgetArtwork = true;
            _heroImageVersion++;
          });
          List<ITunesAlbum> albums = const [];
          try {
            albums = await _itunesService.getArtistAlbumArtworks(
              artistId: candidate.artistId,
              limit: 8,
              forceRefresh: true,
            );
            if (mounted && token == _portraitRequestToken) {
              setState(() {
                _albums = albums;
                _isLoadingAlbums = false;
              });
            }
          } catch (_) {
            if (mounted && token == _portraitRequestToken) {
              setState(() => _isLoadingAlbums = false);
            }
          }
          if (!mounted || token != _portraitRequestToken) return;
          await _refreshArtistPortrait(candidate, albums, token);
          if (mounted && token == _portraitRequestToken) {
            VoxelToast.show(
              context,
              'Updated artist to ${candidate.artistName}',
            );
          }
        },
        onClear: () async {
          final token = ++_portraitRequestToken;
          Navigator.pop(sheetCtx);
          _itunesService.clearCachedArtist(widget.artistName);
          await _deleteCachedArtistImage();
          if (!mounted || token != _portraitRequestToken) return;
          setState(() {
            _artistInfo = null;
            _albums = [];
            _isLoadingAlbums = false;
            _cachedArtistImagePath = null;
            _ignoreWidgetArtwork = true;
            _heroImageVersion++;
          });
          VoxelToast.show(
            context,
            'Cleared cached artist info',
          );
        },
      ),
    );
  }

  Widget _buildDefaultAlbumArt(double size) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.grey[900],
        borderRadius: BorderRadius.circular(4),
      ),
      child: Icon(
        Icons.music_note,
        color: Colors.grey[700],
        size: size * 0.5,
      ),
    );
  }

  void _showSongOptionsSheet(File file) {
    final audioService = context.read<AudioPlayerService>();
    final cachedSong = _metadataCache.createSongFromFile(file);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (context) => SongMenuSheet(
        song: cachedSong,
        accentColor: Colors.deepPurple.shade400,
        options: [
          SongMenuOption(
            icon: Icons.playlist_add_rounded,
            title: 'Add to playlist',
            color: Colors.tealAccent.shade400,
            onTap: () {
              _showAddToPlaylistDialog(file);
            },
          ),
          SongMenuOption(
            icon: Icons.queue_music_rounded,
            title: 'Add to queue',
            color: Colors.blue.shade400,
            onTap: () {
              if (audioService.isRadioPlaying) {
                audioService.addToQueue(cachedSong);
                return;
              }
              if (_isMiniPlayerActive(audioService)) {
                final playlistHandler = context.read<PlaylistHandler>();
                final insertIndex = (audioService.player.currentIndex ?? 0) + 1;
                playlistHandler.insertAtQueue(cachedSong, insertIndex);

                VoxelToast.show(
                  context,
                  'Added to queue',
                  icon: Icons.queue_music_rounded,
                );
              } else {
                audioService.playFileInContextWithPlaylistId(
                    file, widget.songs, 'artist-${widget.artistName}');

                VoxelToast.show(
                  context,
                  'Playing now',
                  icon: Icons.play_arrow_rounded,
                );
              }
            },
          ),
          SongMenuOption(
            icon: Icons.edit_note_rounded,
            title: 'Edit metadata',
            color: Colors.orange.shade400,
            onTap: () async {
              return await _showManualEditDialog(
                  file, cachedSong, Colors.deepPurple.shade400);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showAddToPlaylistDialog(File song) async {
    final audioService = context.read<AudioPlayerService>();
    final customPlaylists = audioService.customPlaylists;

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.grey[900],
        title: const Text('Add to Playlist',
            style: TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Create new playlist option
            ListTile(
              leading: Icon(Icons.add, color: Colors.deepPurple.shade400),
              title: const Text('Create New Playlist',
                  style: TextStyle(color: Colors.white)),
              subtitle: Text('Create a new playlist with this song',
                  style: TextStyle(color: Colors.grey[400])),
              onTap: () async {
                Navigator.of(context).pop();
                await _createPlaylistWithSong(song);
              },
            ),
            if (customPlaylists.isNotEmpty) ...[
              const Divider(color: Colors.grey),
              // Existing playlists
              ...customPlaylists.map((playlist) => ListTile(
                    leading: playlist.artworkPath != null && playlist.artworkPath!.isNotEmpty
                        ? Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 3,
                                  offset: const Offset(0, 1),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: Image.file(
                                File(playlist.artworkPath!),
                                width: 48,
                                height: 48,
                                cacheWidth: 144,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) =>
                                    playlist.artworkColor != null
                                        ? Container(
                                            width: 48,
                                            height: 48,
                                            decoration: BoxDecoration(
                                              color:
                                                  Color(playlist.artworkColor!),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: const Icon(
                                              Icons.queue_music,
                                              color: Colors.white,
                                              size: 20,
                                            ),
                                          )
                                        : Icon(
                                            Icons.queue_music,
                                            color: Colors.deepPurple.shade400,
                                          ),
                              ),
                            ),
                          )
                        : playlist.artworkColor != null
                            ? Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: Colors.deepPurple.shade400,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Icon(
                                  Icons.queue_music,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              )
                            : Icon(Icons.queue_music,
                                color: Colors.deepPurple.shade400),
                    title: Text(playlist.name,
                        style: const TextStyle(color: Colors.white)),
                    subtitle: Text('${playlist.songPaths.length} songs',
                        style: TextStyle(color: Colors.grey[400])),
                    onTap: () {
                      Navigator.of(context).pop();
                      audioService.addSongToCustomPlaylist(playlist.id, song);
                      VoxelToast.show(
                        context,
                        'Added to ${playlist.name}',
                        icon: Icons.playlist_add_rounded,
                      );
                    },
                  )),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text('Cancel', style: TextStyle(color: Colors.grey[400])),
          ),
        ],
      ),
    );
  }

  Future<void> _createPlaylistWithSong(File song) async {
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return const CreatePlaylistDialog(
          titleText: 'Create Playlist',
          actionText: 'Create',
        );
      },
    );

    if (result != null) {
      final audioService = context.read<AudioPlayerService>();
      final playlist = await audioService.createCustomPlaylist(
        result['name'],
        artworkPath: result['artworkPath'],
        artworkColor: result['color'],
      );

      // Add the song to the newly created playlist
      audioService.addSongToCustomPlaylist(playlist.id, song);

      VoxelToast.show(
        context,
        'Created "${result['name']}" and added song',
        icon: Icons.playlist_add_check_rounded,
      );
    }
  }

  Future<void> _updateMetadata(File file) async {
    final audioService = context.read<AudioPlayerService>();

    // Get current song data from cache or file
    final currentSong = await _metadataCache.createSongFromFile(file);

    Song? updatedSong;
    String? errorMessage;

    try {
      // Fetch from API by default
      updatedSong =
          await _metadataService.updateSongMetadata(currentSong).timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          print('Metadata update timed out');
          return currentSong;
        },
      );

      // Save the updated metadata to cache
      await _metadataCache.saveMetadata(updatedSong);

      // Refresh player and queue metadata
      await audioService.refreshCurrentMetadata();

      print('Metadata update completed successfully and saved to cache');

      // Trigger UI refresh
      if (mounted) {
        setState(() {});
      }
    } catch (e) {
      print('Error in _updateMetadata: $e');
      errorMessage = e.toString();
    }

    // Show results or error
    if (errorMessage != null) {
      if (context.mounted) {
        VoxelToast.show(
          context,
          'Error updating metadata',
          icon: Icons.error_outline_rounded,
        );
      }
    } else if (updatedSong != null && context.mounted) {
      final song = updatedSong;
      await showDialog(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: Colors.grey[900],
          title: Row(
            children: [
              Icon(Icons.info_outline, color: Colors.deepPurple.shade400),
              const SizedBox(width: 8),
              const Text('Updated Metadata',
                  style: TextStyle(color: Colors.white)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (song.albumArt.isNotEmpty) ...[
                Center(
                  child: Container(
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black26,
                          blurRadius: 8,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.file(
                        File(song.albumArt),
                        width: 180,
                        height: 180,
                        cacheWidth: 480,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              _buildMetadataRow('Title', song.title),
              _buildMetadataRow('Artist', song.artist),
              _buildMetadataRow('Album', song.album),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                Navigator.of(dialogContext).pop();
                await _showManualEditDialog(
                    file, song, Colors.deepPurple.shade400);
              },
              child: Text('Edit',
                  style: TextStyle(color: Colors.deepPurple.shade400)),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('OK',
                  style: TextStyle(color: Colors.deepPurple.shade400)),
            ),
          ],
        ),
      );
    }
  }

  Future<Song?> _showManualEditDialog(
      File file, Song song, Color accentColor) async {
    final result = await EditMetadataSheet.show(
      context,
      song,
      file,
      accentColor,
    );

    if (result != null && mounted) {
      final editedSong = song.copyWith(
        title: result['title'] as String,
        artist: result['artist'] as String,
        album: result['album'] as String,
        albumArt: result['albumArt'] as String,
      );
      await _metadataCache.saveMetadata(editedSong);
      final audioService = context.read<AudioPlayerService>();
      await audioService.refreshCurrentMetadata();
      if (mounted) setState(() {});
      if (mounted) {
        final bottomPad = MediaQuery.of(context).padding.bottom + 8.0;
        VoxelToast.show(context, 'Metadata updated');
      }
      return editedSong;
    }
    return null;
  }

  Future<void> _showMetadataSearchSheet({
    required BuildContext context,
    required Color accentColor,
    required void Function(void Function()) setParentState,
    required void Function(MetadataResult result, String? artPath) onApply,
    required String currentTitle,
    required String currentArtist,
  }) async {
    final rawArtist = currentArtist.trim();
    final lowerArtist = rawArtist.toLowerCase();
    final isGenericArtist = lowerArtist == 'unknown artist' ||
        lowerArtist == 'untitled artist' ||
        lowerArtist == 'unknown' ||
        lowerArtist == 'untitled';
    final titleController = TextEditingController(text: currentTitle);
    final artistController = TextEditingController(text: isGenericArtist ? '' : rawArtist);
    Future<List<MetadataResult>>? futureResults;
    final Map<String, Future<Uint8List?>> artPreviewCache = {};

    InputDecoration searchFieldDecoration(String hint) {
      return InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey[500]),
        filled: true,
        fillColor: const Color(0xFF232327),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide.none,
        ),
      );
    }

    Future<Uint8List?> fetchCoverArtPreview(String? url) async {
      if (url == null || url.isEmpty) return null;
      final candidates = <String>{
        url,
        url.replaceAll('1000x1000', '600x600'),
        url.replaceAll('1000x1000', '300x300'),
        url.replaceFirst('front-500', 'front-250'),
      }.where((e) => e.isNotEmpty).toList();
      for (final candidate in candidates) {
        try {
          final uri = Uri.parse(candidate);
          final response =
              await http.get(uri).timeout(const Duration(seconds: 3));
          if (response.statusCode >= 200 &&
              response.statusCode < 300 &&
              response.bodyBytes.isNotEmpty) {
            return response.bodyBytes;
          }
        } catch (_) {}
      }
      return null;
    }

    Future<Uint8List?> getPreviewFuture(String? url) {
      if (url == null || url.isEmpty) return Future.value(null);
      return artPreviewCache.putIfAbsent(url, () => fetchCoverArtPreview(url));
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      barrierColor: Colors.black54,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setState) {
          void triggerSearch() {
            setState(() {
              futureResults = _metadataService.searchMetadataOptions(
                title: titleController.text.trim(),
                artist: artistController.text.trim(),
                limit: 12,
              );
            });
          }

          final bottomInset = MediaQuery.of(context).viewInsets.bottom;
          final bottomPadding = MediaQuery.of(context).padding.bottom;
          return AnimatedPadding(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            padding: EdgeInsets.only(bottom: bottomInset),
            child: FractionallySizedBox(
              heightFactor: 0.88,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF151518),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(24)),
                ),
                padding: EdgeInsets.only(bottom: bottomPadding),
                child: Column(
                    children: [
                      const SizedBox(height: 10),
                      Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.grey[700],
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
                        child: Row(
                          children: [
                            Icon(Icons.travel_explore, color: accentColor),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Text(
                                'Find Metadata',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(ctx).pop(),
                              icon: const Icon(Icons.close_rounded,
                                  color: Colors.white70),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Column(
                          children: [
                            TextField(
                              controller: titleController,
                              style: const TextStyle(color: Colors.white),
                              decoration: searchFieldDecoration('Song title'),
                              textInputAction: TextInputAction.next,
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: artistController,
                              style: const TextStyle(color: Colors.white),
                              decoration:
                                  searchFieldDecoration('Artist (optional)'),
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => triggerSearch(),
                            ),
                            const SizedBox(height: 10),
                            SizedBox(
                              width: double.infinity,
                              height: 44,
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: accentColor,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: triggerSearch,
                                icon:
                                    const Icon(Icons.search_rounded, size: 18),
                                label: const Text('Search metadata'),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: Container(
                          margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF131316),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: FutureBuilder<List<MetadataResult>>(
                            future: futureResults,
                            builder: (context, snapshot) {
                              if (snapshot.connectionState ==
                                  ConnectionState.waiting) {
                                return Center(
                                  child: SizedBox(
                                    width: 34,
                                    height: 34,
                                    child: ExpressiveLoadingIndicator(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary,
                                    ),
                                  ),
                                );
                              }

                              if (futureResults == null) {
                                return Center(
                                  child: Text(
                                    'Search by title and artist to get matches',
                                    style: TextStyle(
                                        color: Colors.grey[500], fontSize: 13),
                                  ),
                                );
                              }

                              if (snapshot.hasError) {
                                return Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(
                                    'Search failed: ${snapshot.error}',
                                    style: const TextStyle(
                                        color: Colors.redAccent),
                                  ),
                                );
                              }

                              final results = snapshot.data ?? [];
                              if (results.isEmpty) {
                                return Center(
                                  child: Text(
                                    'No matches found. Try different keywords.',
                                    style: TextStyle(
                                        color: Colors.grey[500], fontSize: 13),
                                  ),
                                );
                              }

                              return ListView.separated(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 6),
                                itemCount: results.length,
                                separatorBuilder: (_, __) => Divider(
                                    color: Colors.grey.shade800, height: 1),
                                itemBuilder: (context, index) {
                                  final res = results[index];
                                  final isITunes =
                                      (res.source ?? '').toLowerCase() ==
                                          'itunes';

                                  return Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: RepaintBoundary(
                                      child: ApplyableMetadataItem(
                                        result: res,
                                        isITunes: isITunes,
                                        metadataService: _metadataService,
                                        onApply: (artPath) {
                                          Navigator.of(ctx).pop();
                                          onApply(res, artPath);
                                        },
                                        getPreviewFuture: getPreviewFuture,
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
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

  Widget _buildMetadataRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 60,
            child: Text(
              '$label:',
              style: TextStyle(
                color: Colors.grey[400],
                fontSize: 14,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ShimmerBox extends StatefulWidget {
  final double? height;
  final double? width;

  const _ShimmerBox({this.height, this.width});

  @override
  State<_ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<_ShimmerBox>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
    _animation = Tween<double>(begin: -1.5, end: 2.5).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOutSine),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Container(
          height: widget.height,
          width: widget.width,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment(_animation.value - 1, 0),
              end: Alignment(_animation.value, 0),
              colors: [
                Colors.grey[900]!,
                Colors.grey[850]!,
                Colors.grey[800]!,
                Colors.grey[850]!,
                Colors.grey[900]!,
              ],
              stops: const [0.0, 0.25, 0.5, 0.75, 1.0],
            ),
          ),
        );
      },
    );
  }
}

class _WrongArtistSheet extends StatefulWidget {
  final String artistName;
  final int? currentArtistId;
  final ITunesService itunesService;
  final ValueChanged<ITunesArtist> onSelect;
  final VoidCallback onClear;

  const _WrongArtistSheet({
    required this.artistName,
    this.currentArtistId,
    required this.itunesService,
    required this.onSelect,
    required this.onClear,
  });

  @override
  State<_WrongArtistSheet> createState() => _WrongArtistSheetState();
}

class _WrongArtistSheetState extends State<_WrongArtistSheet> {
  late final TextEditingController _searchController =
      TextEditingController(text: widget.artistName);
  List<ITunesArtist> _results = [];
  final Map<int, ITunesAlbum?> _previewAlbums = {};
  bool _searching = false;
  bool _hasSearched = false;
  int _searchToken = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _runSearch();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _runSearch() async {
    final query = _searchController.text.trim();
    if (query.isEmpty) return;
    final token = ++_searchToken;
    setState(() {
      _searching = true;
      _hasSearched = true;
      _previewAlbums.clear();
    });
    final found =
        await widget.itunesService.searchArtists(term: query, limit: 8);
    if (!mounted || token != _searchToken) return;
    setState(() {
      _results = found;
      _searching = false;
    });
    // Fetch each candidate's top album artwork + name in parallel so the user
    // can visually identify the right artist.
    for (final candidate in found) {
      final cached = widget.itunesService.getCachedAlbumsSync(candidate.artistId);
      if (cached != null) {
        if (mounted && token == _searchToken) {
          setState(() {
            _previewAlbums[candidate.artistId] =
                cached.isNotEmpty ? cached.first : null;
          });
        }
        continue;
      }
      widget.itunesService
          .getArtistAlbumArtworks(artistId: candidate.artistId, limit: 1)
          .then((albums) {
        if (!mounted || token != _searchToken) return;
        setState(() {
          _previewAlbums[candidate.artistId] =
              albums.isNotEmpty ? albums.first : null;
        });
      }).catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 12,
        bottom: MediaQuery.of(context).viewInsets.bottom +
            MediaQuery.of(context).padding.bottom +
            20,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.78,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.grey[700],
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const Text(
              'Not the right artist?',
              style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Pick the matching artist for "${widget.artistName}" below.',
              style: TextStyle(color: Colors.grey[400], fontSize: 13),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    style: const TextStyle(color: Colors.white),
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _runSearch(),
                    decoration: InputDecoration(
                      hintText: 'Search artist name...',
                      hintStyle: TextStyle(color: Colors.grey[500]),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        color: Colors.grey[400],
                        size: 20,
                      ),
                      filled: true,
                      fillColor: scheme.surfaceContainerHighest,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: _searching ? null : _runSearch,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 14,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: const Text('Search'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_searching)
              const Padding(
                padding: EdgeInsets.all(28),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_results.isNotEmpty)
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _results.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final candidate = _results[i];
                    final isCurrent = widget.currentArtistId != null &&
                        candidate.artistId == widget.currentArtistId;
                    final previewLoaded =
                        _previewAlbums.containsKey(candidate.artistId);
                    final previewAlbum = _previewAlbums[candidate.artistId];
                    final artUrl = previewAlbum?.artworkUrl ?? '';
                    final hasArt = artUrl.startsWith('http://') ||
                        artUrl.startsWith('https://');
                    final subtitleParts = <String>[
                      if (candidate.primaryGenre.isNotEmpty)
                        candidate.primaryGenre,
                      if (previewAlbum != null &&
                          previewAlbum.albumName.isNotEmpty)
                        previewAlbum.albumName,
                    ];

                    return Material(
                      color: isCurrent
                          ? scheme.primaryContainer.withValues(alpha: 0.25)
                          : scheme.surfaceContainerHighest
                              .withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => widget.onSelect(candidate),
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isCurrent
                                  ? scheme.primary.withValues(alpha: 0.7)
                                  : Colors.transparent,
                              width: 1.2,
                            ),
                          ),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: SizedBox(
                                  width: 52,
                                  height: 52,
                                  child: !previewLoaded
                                      ? const _ShimmerBox()
                                      : hasArt
                                          ? CachedNetworkImage(
                                              imageUrl: artUrl,
                                              fit: BoxFit.cover,
                                              memCacheWidth: 160,
                                              memCacheHeight: 160,
                                              placeholder: (_, __) =>
                                                  const _ShimmerBox(),
                                              errorWidget: (_, __, ___) =>
                                                  Container(
                                                color: scheme.primaryContainer,
                                                child: Icon(
                                                  Icons.person_rounded,
                                                  color:
                                                      scheme.onPrimaryContainer,
                                                ),
                                              ),
                                            )
                                          : Container(
                                              color: scheme.primaryContainer,
                                              child: Icon(
                                                Icons.person_rounded,
                                                color:
                                                    scheme.onPrimaryContainer,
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
                                      candidate.artistName,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      subtitleParts.isNotEmpty
                                          ? subtitleParts.join(' • ')
                                          : 'Artist',
                                      style: TextStyle(
                                        color: Colors.grey[400],
                                        fontSize: 13,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                isCurrent
                                    ? Icons.check_circle_rounded
                                    : Icons.chevron_right_rounded,
                                color: isCurrent
                                    ? scheme.primary
                                    : Colors.grey[500],
                                size: 22,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              )
            else if (_hasSearched)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: Text(
                    'No matching artists found.',
                    style: TextStyle(color: Colors.grey[400]),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: widget.onClear,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Clear cached artist match'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
