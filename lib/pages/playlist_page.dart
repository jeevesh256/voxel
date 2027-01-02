import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:material3_expressive_loading_indicator/material3_expressive_loading_indicator.dart';
import 'package:provider/provider.dart';
import '../models/settings_model.dart';
import '../services/audio_service.dart';
import '../services/playlist_handler.dart';
import '../services/metadata_service.dart';
import '../services/song_metadata_cache.dart';
import '../widgets/create_playlist_dialog.dart';
import '../widgets/applyable_metadata_item.dart';
import '../widgets/song_menu_sheet.dart';
import '../widgets/edit_metadata_sheet.dart';
import '../models/custom_playlist.dart';
import '../models/song.dart';
import '../widgets/voxel_toast.dart';
import '../widgets/player_theme_wrapper.dart';
import '../widgets/squishy_action_button.dart';
import '../utils/m3e_scroll_behavior.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:http/http.dart' as http;
import 'dart:typed_data';
import 'dart:io';

enum SortOption { name, dateAdded, artist, album }

class PlaylistPage extends StatefulWidget {
  final String playlistId;
  final String title;
  final IconData icon;
  final bool allowReorder;

  const PlaylistPage({
    super.key,
    required this.playlistId,
    required this.title,
    required this.icon,
    this.allowReorder = false,
  });

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  String _searchQuery = '';
  SortOption _sortOption = SortOption.dateAdded;
  bool _isAscending = false;
  bool _isSearching = false;
  final TextEditingController _searchController = TextEditingController();
  final MetadataService _metadataService = MetadataService();
  final SongMetadataCache _metadataCache = SongMetadataCache();

  // Performance optimization: Cache filtered songs
  List<File>? _cachedFilteredSongs;
  String _lastSearchQuery = '';
  SortOption _lastSortOption = SortOption.dateAdded;
  bool _lastIsAscending = false;
  int _lastSongCount = 0;
  bool _isLoadingSongs = false;

  late Color _playlistColor;
  late Color _playlistColorSubtle;
  late Color _playlistColorFaint;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _initializeCache();
    _metadataCache.artworkVersion.addListener(_onMetadataUpdated);
    if (widget.playlistId == 'offline') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          context.read<AudioPlayerService>().initOfflineFiles();
        }
      });
    }
  }

  void _onMetadataUpdated() {
    if (mounted) {
      setState(() {
        _cachedFilteredSongs = null;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playlistColor = Theme.of(context).colorScheme.primaryContainer;
    _playlistColorSubtle = _playlistColor.withOpacity(0.7);
    _playlistColorFaint = _playlistColor.withOpacity(0.15);
  }

  Future<void> _initializeCache() async {
    await _metadataCache.initialize();
  }

  @override
  void dispose() {
    _metadataCache.artworkVersion.removeListener(_onMetadataUpdated);
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool _isMiniPlayerActive(AudioPlayerService audioService) {
    final seqState = audioService.player.sequenceState;
    return seqState?.sequence.isNotEmpty ?? false;
  }

  List<File> _getFilteredAndSortedSongs(List<File> songs) {
    // Check if we can use cached results for performance
    if (_cachedFilteredSongs != null &&
        _lastSearchQuery == _searchQuery &&
        _lastSortOption == _sortOption &&
        _lastIsAscending == _isAscending &&
        _lastSongCount == songs.length) {
      return _cachedFilteredSongs!;
    }

    // Process songs in chunks to avoid blocking UI for large playlists
    if (songs.length > 200 && !_isLoadingSongs) {
      _processLargePlaylists(songs);
      return _cachedFilteredSongs ?? [];
    }

    final entries = songs
        .map((file) => MapEntry(file, _metadataCache.createSongFromFile(file)))
        .toList();

    // Filter by search query (use title/artist/filename)
    final query = _searchQuery.toLowerCase();
    List<MapEntry<File, Song>> filtered = entries.where((entry) {
      final song = entry.value;
      final filename = entry.key.path
          .split('/')
          .last
          .replaceAll(RegExp(r'\.(mp3|m4a|wav|aac|flac)$'), '');
      return song.title.toLowerCase().contains(query) ||
          song.artist.toLowerCase().contains(query) ||
          filename.toLowerCase().contains(query);
    }).toList();

    switch (_sortOption) {
      case SortOption.name:
        filtered.sort((a, b) {
          final nameA = a.value.title.toLowerCase();
          final nameB = b.value.title.toLowerCase();
          return _isAscending ? nameA.compareTo(nameB) : nameB.compareTo(nameA);
        });
        break;
      case SortOption.dateAdded:
        if (widget.playlistId == 'liked') {
          if (_isAscending) {
            filtered = filtered.reversed.toList();
          }
        } else {
          filtered.sort((a, b) {
            final statA = a.key.statSync();
            final statB = b.key.statSync();
            return _isAscending
                ? statA.modified.compareTo(statB.modified)
                : statB.modified.compareTo(statA.modified);
          });
        }
        break;
      case SortOption.artist:
        filtered.sort((a, b) {
          final artistA = a.value.artist.toLowerCase();
          final artistB = b.value.artist.toLowerCase();
          final cmp = _isAscending
              ? artistA.compareTo(artistB)
              : artistB.compareTo(artistA);
          if (cmp != 0) return cmp;
          final nameA = a.value.title.toLowerCase();
          final nameB = b.value.title.toLowerCase();
          return _isAscending ? nameA.compareTo(nameB) : nameB.compareTo(nameA);
        });
        break;
      case SortOption.album:
        filtered.sort((a, b) {
          final albumA = (a.value.album.isNotEmpty ? a.value.album : 'Unknown')
              .toLowerCase();
          final albumB = (b.value.album.isNotEmpty ? b.value.album : 'Unknown')
              .toLowerCase();
          final albumCompare = _isAscending
              ? albumA.compareTo(albumB)
              : albumB.compareTo(albumA);
          if (albumCompare != 0) return albumCompare;
          final nameA = a.value.title.toLowerCase();
          final nameB = b.value.title.toLowerCase();
          return _isAscending ? nameA.compareTo(nameB) : nameB.compareTo(nameA);
        });
        break;
    }

    final result = filtered.map((e) => e.key).toList();

    // Cache the results for better performance
    _cachedFilteredSongs = result;
    _lastSearchQuery = _searchQuery;
    _lastSortOption = _sortOption;
    _lastIsAscending = _isAscending;
    _lastSongCount = songs.length;

    return result;
  }

  // Process large playlists asynchronously to prevent UI blocking
  void _processLargePlaylists(List<File> songs) async {
    if (_isLoadingSongs) return;

    setState(() {
      _isLoadingSongs = true;
    });

    // Process in background
    final result = await Future.microtask(() {
      final entries = songs
          .map(
              (file) => MapEntry(file, _metadataCache.createSongFromFile(file)))
          .toList();

      final query = _searchQuery.toLowerCase();
      List<MapEntry<File, Song>> filtered = entries.where((entry) {
        final song = entry.value;
        final filename = entry.key.path
            .split('/')
            .last
            .replaceAll(RegExp(r'\.(mp3|m4a|wav|aac|flac)$'), '');
        return song.title.toLowerCase().contains(query) ||
            song.artist.toLowerCase().contains(query) ||
            filename.toLowerCase().contains(query);
      }).toList();

      // Apply sorting logic (same as main method)
      switch (_sortOption) {
        case SortOption.name:
          filtered.sort((a, b) {
            final nameA = a.value.title.toLowerCase();
            final nameB = b.value.title.toLowerCase();
            return _isAscending
                ? nameA.compareTo(nameB)
                : nameB.compareTo(nameA);
          });
          break;
        case SortOption.dateAdded:
          if (widget.playlistId == 'liked') {
            if (_isAscending) {
              filtered = filtered.reversed.toList();
            }
          } else {
            filtered.sort((a, b) {
              final statA = a.key.statSync();
              final statB = b.key.statSync();
              return _isAscending
                  ? statA.modified.compareTo(statB.modified)
                  : statB.modified.compareTo(statA.modified);
            });
          }
          break;
        case SortOption.artist:
          filtered.sort((a, b) {
            final artistA = a.value.artist.toLowerCase();
            final artistB = b.value.artist.toLowerCase();
            final cmp = _isAscending
                ? artistA.compareTo(artistB)
                : artistB.compareTo(artistA);
            if (cmp != 0) return cmp;
            final nameA = a.value.title.toLowerCase();
            final nameB = b.value.title.toLowerCase();
            return _isAscending
                ? nameA.compareTo(nameB)
                : nameB.compareTo(nameA);
          });
          break;
        case SortOption.album:
          filtered.sort((a, b) {
            final albumA =
                (a.value.album.isNotEmpty ? a.value.album : 'Unknown')
                    .toLowerCase();
            final albumB =
                (b.value.album.isNotEmpty ? b.value.album : 'Unknown')
                    .toLowerCase();
            final albumCompare = _isAscending
                ? albumA.compareTo(albumB)
                : albumB.compareTo(albumA);
            if (albumCompare != 0) return albumCompare;
            final nameA = a.value.title.toLowerCase();
            final nameB = b.value.title.toLowerCase();
            return _isAscending
                ? nameA.compareTo(nameB)
                : nameB.compareTo(nameA);
          });
          break;
      }

      return filtered.map((e) => e.key).toList();
    });

    if (mounted) {
      setState(() {
        _cachedFilteredSongs = result;
        _lastSearchQuery = _searchQuery;
        _lastSortOption = _sortOption;
        _lastIsAscending = _isAscending;
        _lastSongCount = songs.length;
        _isLoadingSongs = false;
      });
    }
  }

  // Clear cache when filters change
  void _clearSongCache() {
    _cachedFilteredSongs = null;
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
            Material(
              color: Colors.transparent,
              child: ListTile(
                leading: Icon(Icons.add, color: _playlistColor),
                title: const Text('Create New Playlist',
                    style: TextStyle(color: Colors.white)),
                subtitle: Text('Create a new playlist with this song',
                    style: TextStyle(color: Colors.grey[400])),
                onTap: () async {
                  Navigator.of(context).pop();
                  await _createPlaylistWithSong(song);
                },
              ),
            ),
            if (customPlaylists.isNotEmpty) ...[
              const Divider(color: Colors.grey),
              // Existing playlists
              ...customPlaylists.map((playlist) => Material(
                    color: Colors.transparent,
                    child: ListTile(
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
                                  fit: BoxFit.cover,
                                  cacheWidth: 150,
                                  cacheHeight: 150,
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
                                    color: _playlistColor,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Icon(
                                    Icons.queue_music,
                                    color: Colors.white,
                                    size: 20,
                                  ),
                                )
                              : Icon(Icons.queue_music, color: _playlistColor),
                      title: Text(playlist.name,
                          style: const TextStyle(color: Colors.white)),
                      onTap: () {
                        Navigator.of(context).pop();
                        audioService.addSongToCustomPlaylist(playlist.id, song);
                      VoxelToast.show(
                          context,
                          'Added to ${playlist.name}',
                          icon: Icons.playlist_add_rounded,
                        );
                      },
                    ),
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

  Future<Song?> _showManualEditDialog(
      File file, Song song, Color accentColor) async {
    final result = await EditMetadataSheet.show(
      context,
      song,
      file,
      accentColor,
    );

    if (result != null && mounted) {
      // Save manual edits
      final editedSong = song.copyWith(
        title: result['title'] as String,
        artist: result['artist'] as String,
        album: result['album'] as String,
        albumArt: result['albumArt'] as String,
      );

      await _metadataCache.saveMetadata(editedSong);

      // Refresh player and queue metadata
      final audioService = context.read<AudioPlayerService>();
      await audioService.refreshCurrentMetadata();

      // Clear song cache to force refresh
      _clearSongCache();

      // Refresh UI
      setState(() {});

      // Show confirmation
      if (mounted) {
        VoxelToast.show(
          context,
          'Metadata updated',
          icon: Icons.check_circle_outline_rounded,
        );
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
    final Map<String, Future<Uint8List?>> _artPreviewCache = {};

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
              } catch (_) {
                // Best-effort only; keep quiet to avoid log spam
              }
            }
            return null;
          }

          Future<Uint8List?> getPreviewFuture(String? url) {
            if (url == null || url.isEmpty) return Future.value(null);
            if (_artPreviewCache.containsKey(url)) {
              return _artPreviewCache[url]!;
            }
            final future = fetchCoverArtPreview(url);
            _artPreviewCache[url] = future;
            return future;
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
                                  final result = results[index];
                                  final isITunes =
                                      (result.source ?? '').toLowerCase() ==
                                          'itunes';

                                  return Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: RepaintBoundary(
                                      child: ApplyableMetadataItem(
                                        result: result,
                                        isITunes: isITunes,
                                        metadataService: _metadataService,
                                        onApply: (artPath) {
                                          Navigator.of(ctx).pop();
                                          onApply(result, artPath);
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

    // Intentionally not disposing controllers here to avoid use-after-dispose during closing animations
  }

  void _showSongOptionsSheet(File file, Color accentColor) {
    final audioService = context.read<AudioPlayerService>();
    final allSongs = audioService.getPlaylistSongs(widget.playlistId);
    final songs = _getFilteredAndSortedSongs(allSongs);
    final cachedSong = _metadataCache.createSongFromFile(file);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (context) => SongMenuSheet(
        song: cachedSong,
        accentColor: accentColor,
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
                    file, songs, widget.playlistId);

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
              return await _showManualEditDialog(file, cachedSong, _playlistColor);
            },
          ),
          SongMenuOption(
            icon: Icons.remove_circle_outline_rounded,
            title: 'Remove from playlist',
            color: Colors.red.shade400,
            onTap: () {
              audioService.removeSongFromPlaylist(widget.playlistId, file);

              VoxelToast.show(
                context,
                'Removed from playlist',
                icon: Icons.remove_circle_outline_rounded,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSortMenu(Color playlistColor, Color _playlistColorSubtle,
      {Color? iconColor}) {
    final options = [
      (
        icon: Icons.sort_by_alpha,
        label: 'Name',
        value: SortOption.name,
      ),
      (
        icon: Icons.schedule,
        label: 'Date Added',
        value: SortOption.dateAdded,
      ),
      (
        icon: Icons.person_outline,
        label: 'Artist',
        value: SortOption.artist,
      ),
      (
        icon: Icons.album,
        label: 'Album',
        value: SortOption.album,
      ),
    ];

    final resolvedIconColor = iconColor ?? _playlistColor;

    return IconButton(
      icon: const Icon(Icons.sort),
      color: resolvedIconColor,
      tooltip: 'Sort',
      onPressed: _showSortSheet,
    );
  }

  void _showSortSheet() {
    final options = [
      (
        icon: Icons.sort_by_alpha,
        label: 'Name',
        value: SortOption.name,
      ),
      (
        icon: Icons.schedule,
        label: 'Date Added',
        value: SortOption.dateAdded,
      ),
      (
        icon: Icons.person_outline,
        label: 'Artist',
        value: SortOption.artist,
      ),
      (
        icon: Icons.album,
        label: 'Album',
        value: SortOption.album,
      ),
    ];

        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          useRootNavigator: true,
          backgroundColor: Colors.transparent,
          builder: (ctx) {
            final scheme = Theme.of(ctx).colorScheme;
            return Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              ),
              padding: EdgeInsets.only(
                top: 12,
                bottom: MediaQuery.of(ctx).padding.bottom + 20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Drag Handle
                  Container(
                    width: 38,
                    height: 4.5,
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withOpacity(0.4),
                      borderRadius: BorderRadius.circular(2.25),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Sort Playlist',
                    style: TextStyle(
                      color: scheme.onSurface,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ...options.map((opt) {
                    final isSelected = _sortOption == opt.value;
                    return Material(
                      color: Colors.transparent,
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 2),
                        leading: Icon(opt.icon,
                            color: isSelected
                                ? scheme.primary
                                : scheme.onSurfaceVariant.withOpacity(0.7)),
                        title: Text(
                          opt.label,
                          style: TextStyle(
                            color: isSelected
                                ? scheme.primary
                                : scheme.onSurface,
                            fontWeight: isSelected
                                ? FontWeight.w600
                                : FontWeight.normal,
                            fontSize: 15,
                          ),
                        ),
                        trailing: isSelected
                            ? Icon(
                                _isAscending
                                    ? Icons.arrow_upward_rounded
                                    : Icons.arrow_downward_rounded,
                                color: scheme.primary,
                                size: 20,
                              )
                            : null,
                        onTap: () {
                          Navigator.pop(ctx);
                          setState(() {
                            if (_sortOption == opt.value) {
                              _isAscending = !_isAscending;
                            } else {
                              _sortOption = opt.value;
                              _isAscending = false;
                            }
                          });
                          _clearSongCache();
                        },
                      ),
                    );
                  }),
                ],
              ),
            );
          },
        );
  }

  Widget _buildDefaultHero() {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              _playlistColor.withValues(alpha: 0.36),
              scheme.surfaceContainerLow,
            ),
            scheme.surface,
          ],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.75, -0.85),
                radius: 1.25,
                colors: [
                  _playlistColor.withValues(alpha: 0.32),
                  Colors.transparent,
                ],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-0.85, -0.35),
                radius: 1.0,
                colors: [
                  scheme.tertiary.withValues(alpha: 0.14),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroBackground(
    CustomPlaylist? customPlaylist,
    String? builtInArtworkPath,
  ) {
    final artPath = (customPlaylist?.artworkPath != null &&
            customPlaylist!.artworkPath!.isNotEmpty)
        ? customPlaylist.artworkPath
        : builtInArtworkPath;
    if (artPath != null && artPath.isNotEmpty) {
      return Image.file(
        File(artPath),
        key: ValueKey(artPath),
        fit: BoxFit.cover,
        cacheWidth: 600,
        errorBuilder: (_, __, ___) => _buildDefaultHero(),
      );
    }
    return _buildDefaultHero();
  }

  void _showEditBuiltInPlaylistDialog() {
    final settings = context.read<SettingsModel>();
    final currentArt = settings.getBuiltInPlaylistArtwork(widget.playlistId);
    final scheme = Theme.of(context).colorScheme;
    final themeColor =
        widget.playlistId == 'offline' ? scheme.secondary : scheme.primary;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => CreatePlaylistDialog(
        initialName: widget.title,
        initialArtworkPath: currentArt,
        initialColor: themeColor.toARGB32(),
        showColorPicker: false,
        titleText: 'Edit Playlist',
        actionText: 'Save',
        onSubmit: (name, artworkPath, clearArtwork, color) async {
          if (clearArtwork) {
            await settings.setBuiltInPlaylistArtwork(widget.playlistId, null);
          } else if (artworkPath != null && artworkPath.isNotEmpty) {
            await settings.setBuiltInPlaylistArtwork(
              widget.playlistId,
              artworkPath,
            );
          }
          if (mounted) {
            setState(() {});
            VoxelToast.show(
              context,
              'Playlist updated',
              icon: Icons.check_rounded,
            );
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();
    final allSongs = audioService.getPlaylistSongs(widget.playlistId);
    final songs = _getFilteredAndSortedSongs(allSongs);
    final isCustomPlaylist =
        audioService.getCustomPlaylist(widget.playlistId) != null;
    final customPlaylist = audioService.getCustomPlaylist(widget.playlistId);
    final builtInArtworkPath = context.select<SettingsModel, String?>(
      (s) => s.getBuiltInPlaylistArtwork(widget.playlistId),
    );

    String? artworkPath;
    if (isCustomPlaylist &&
        customPlaylist?.artworkPath != null &&
        customPlaylist!.artworkPath!.isNotEmpty) {
      artworkPath = customPlaylist.artworkPath;
    } else if (builtInArtworkPath != null && builtInArtworkPath.isNotEmpty) {
      artworkPath = builtInArtworkPath;
    }

    return PlayerThemeWrapper(
      artPath: artworkPath,
      fallbackColor: customPlaylist?.artworkColor != null
          ? Color(customPlaylist!.artworkColor!)
          : (widget.playlistId == 'offline'
              ? Theme.of(context).colorScheme.secondary
              : Theme.of(context).colorScheme.primary),
      builder: (context, colorScheme, extractedColor) {
        return Theme(
          data: Theme.of(context).copyWith(colorScheme: colorScheme),
          child: Builder(
            builder: (context) {
              _playlistColor = extractedColor;
              _playlistColorSubtle = _playlistColor.withOpacity(0.7);
              _playlistColorFaint = _playlistColor.withOpacity(0.15);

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
          actions: [
            IconButton(
              icon: const Icon(Icons.more_vert, color: Colors.white),
              tooltip: 'Playlist options',
              onPressed: () {
                if (isCustomPlaylist) {
                  _showPlaylistOptionsSheet(customPlaylist!);
                } else {
                  _showBuiltInPlaylistOptionsSheet(songs, audioService);
                }
              },
            ),
          ],
        ),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: CustomScrollView(
          controller: _scrollController,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          cacheExtent: 600.0,
          slivers: [
          // Hero header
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
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Theme.of(context).colorScheme.surfaceContainerLow,
                          Theme.of(context).colorScheme.surface,
                        ],
                      ),
                    ),
                    child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // Artwork collage or custom cover background
                      _buildHeroBackground(customPlaylist, builtInArtworkPath),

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
                              Colors.black.withValues(alpha: 0.14),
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
                // Playlist info at bottom of hero
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: 24,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          fontSize: 48,
                          fontWeight: FontWeight.w900,
                          height: 1.0,
                          letterSpacing: -1.0,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _isLoadingSongs
                             ? 'Loading...'
                            : '${allSongs.length} ${allSongs.length == 1 ? 'song' : 'songs'}',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            ),
          ),

          // Loading indicator
          if (_isLoadingSongs)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: ExpressiveLoadingIndicator(),
                    ),
                    SizedBox(width: 12),
                    Text('Loading songs...',
                        style: TextStyle(color: Colors.grey)),
                  ],
                ),
              ),
            ),

          // Play / shuffle buttons
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
              child: Row(
                children: [
                  // Circular play button
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary,
                      shape: BoxShape.circle,
                    ),
                    child: IconButton(
                      icon: Icon(
                        Icons.play_arrow_rounded,
                        size: 32,
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                      onPressed: (songs.isEmpty || _isLoadingSongs)
                          ? null
                          : () => audioService.playFilteredPlaylist(
                              widget.playlistId, songs),
                    ),
                  ),
                  const SizedBox(width: 16),
                  // Single continuous morphing capsule: Default <-> Search
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final scheme = Theme.of(context).colorScheme;
                        final targetWidth = _isSearching
                            ? constraints.maxWidth
                            : math.min(204.0, constraints.maxWidth);
                        final baseBg = scheme.surfaceContainerHighest
                            .withValues(alpha: 0.78);

                        final Widget content;
                        if (_isSearching) {
                          content = SizedBox(
                            key: const ValueKey('playlist_search_pill'),
                            height: 46,
                            child: Container(
                              decoration: BoxDecoration(
                                color: scheme.surfaceContainerHighest
                                    .withValues(alpha: 0.88),
                                borderRadius: BorderRadius.circular(23),
                              ),
                              child: Row(
                                children: [
                                  const SizedBox(width: 14),
                                  Icon(
                                    Icons.search_rounded,
                                    size: 19,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TextField(
                                      controller: _searchController,
                                      autofocus: true,
                                      style: TextStyle(
                                        color: scheme.onSurface,
                                        fontSize: 15,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: 'Search songs...',
                                        hintStyle: TextStyle(
                                          color: scheme.onSurfaceVariant,
                                          fontSize: 15,
                                        ),
                                        border: InputBorder.none,
                                        isDense: true,
                                        contentPadding: EdgeInsets.zero,
                                      ),
                                      onChanged: (value) {
                                        setState(() {
                                          _searchQuery = value;
                                        });
                                        _clearSongCache();
                                      },
                                    ),
                                  ),
                                  IconButton(
                                    icon: Icon(
                                      Icons.close_rounded,
                                      size: 19,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 40,
                                      minHeight: 40,
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        _isSearching = false;
                                        _searchQuery = '';
                                        _searchController.clear();
                                      });
                                      _clearSongCache();
                                    },
                                  ),
                                  const SizedBox(width: 2),
                                ],
                              ),
                            ),
                          );
                        } else {
                          content = SizedBox(
                            key: const ValueKey('playlist_action_group'),
                            height: 46,
                            child: ExpressiveButtonGroup(
                              height: 46,
                              flexWeights: const [1.0, 1.8],
                              items: [
                                SquishyButtonParams(
                                  backgroundColor: baseBg,
                                  foregroundColor: scheme.onSurface,
                                  icon: const Icon(
                                    Icons.shuffle_rounded,
                                    size: 20,
                                  ),
                                  onTap: (songs.isEmpty || _isLoadingSongs)
                                      ? null
                                      : () {
                                          final shuffled =
                                              List<File>.from(songs)..shuffle();
                                          audioService.playFilteredPlaylist(
                                            widget.playlistId,
                                            shuffled,
                                            shuffled: true,
                                            unshuffledOrder: songs,
                                          );
                                        },
                                ),
                                SquishyButtonParams(
                                  backgroundColor: baseBg,
                                  foregroundColor: scheme.onSurface,
                                  icon: const Icon(
                                    Icons.search_rounded,
                                    size: 19,
                                  ),
                                  label: const Text('Search'),
                                  onTap: () {
                                    setState(() => _isSearching = true);
                                  },
                                ),
                              ],
                            ),
                          );
                        }

                        return Align(
                          alignment: Alignment.centerLeft,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 340),
                            curve: const Cubic(0.2, 0.9, 0.25, 1.04),
                            width: targetWidth,
                            height: 46,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              switchInCurve: Curves.easeOutCubic,
                              switchOutCurve: Curves.easeInCubic,
                              transitionBuilder: (child, anim) {
                                final scale = Tween<double>(
                                  begin: 0.92,
                                  end: 1.0,
                                ).animate(anim);
                                return FadeTransition(
                                  opacity: anim,
                                  child: ScaleTransition(
                                    scale: scale,
                                    alignment: Alignment.centerLeft,
                                    child: child,
                                  ),
                                );
                              },
                              child: content,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Songs list
          SliverFixedExtentList.builder(
            itemExtent: 72.0,
            itemCount: songs.length,
            itemBuilder: (context, index) {
              final file = songs[index];
              return RepaintBoundary(
                child: _OptimizedSongTile(
                  key: ValueKey(file.path),
                  file: file,
                  audioService: audioService,
                  metadataCache: _metadataCache,
                  playlistColor: _playlistColor,
                  onTap: () => audioService.playFileInContextWithPlaylistId(
                      file, songs, widget.playlistId),
                  onMoreTap: () =>
                      _showSongOptionsSheet(file, _playlistColor),
                ),
              );
            },
          ),

          SliverToBoxAdapter(
            child: SizedBox(
              height: MediaQuery.of(context).padding.bottom + 16.0,
            ),
          ),
        ],
      ),
      ),
    );
  }),
        );
      },
    );
  }

  void _showBuiltInPlaylistOptionsSheet(
    List<File> songs,
    AudioPlayerService audioService,
  ) {
    final builtInArt = context
        .read<SettingsModel>()
        .getBuiltInPlaylistArtwork(widget.playlistId);
    final menuSong = Song(
      id: widget.playlistId,
      filePath: builtInArt ?? '',
      title: widget.title,
      artist: 'Playlist',
      album: '${songs.length} ${songs.length == 1 ? 'song' : 'songs'}',
      albumArt: builtInArt ?? '',
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (ctx) => SongMenuSheet(
        song: menuSong,
        accentColor: _playlistColor,
        showLikeButton: false,
        onPlayTap: () async {
          if (songs.isNotEmpty && !_isLoadingSongs) {
            await audioService.playFilteredPlaylist(widget.playlistId, songs);
          }
        },
        options: [
          SongMenuOption(
            icon: Icons.queue_music_rounded,
            title: 'Add to queue',
            color: _playlistColor,
            onTap: () async {
              final songList =
                  songs.map((f) => audioService.getSongFromFile(f)).toList();
              if (songList.isNotEmpty) {
                await audioService.addSongsToQueue(songList);
              }
            },
          ),
          SongMenuOption(
            icon: Icons.edit_rounded,
            title: 'Edit playlist',
            color: _playlistColor,
            onTap: _showEditBuiltInPlaylistDialog,
          ),
          SongMenuOption(
            icon: Icons.sort_rounded,
            title: 'Sort',
            color: _playlistColor,
            onTap: _showSortSheet,
          ),
        ],
      ),
    );
  }

  void _showPlaylistOptionsSheet(CustomPlaylist playlist) {
    final songCount = playlist.songPaths.length;
    final accentColor = playlist.artworkColor is int
        ? Color(playlist.artworkColor as int)
        : _playlistColor;
    final menuSong = Song(
      id: playlist.id,
      filePath: playlist.artworkPath ?? '',
      title: playlist.name,
      artist: 'Playlist',
      album: '$songCount ${songCount == 1 ? 'song' : 'songs'}',
      albumArt: playlist.artworkPath ?? '',
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (ctx) => SongMenuSheet(
        song: menuSong,
        accentColor: accentColor,
        showLikeButton: false,
        onPlayTap: () async {
          final audioService = context.read<AudioPlayerService>();
          await audioService.playPlaylist(playlist.id);
        },
        options: [
          SongMenuOption(
            icon: Icons.queue_music_rounded,
            title: 'Add to queue',
            color: accentColor,
            onTap: () async {
              final audioService = context.read<AudioPlayerService>();
              final songs = audioService.getPlaylistSongs(playlist.id);
              final songList = songs.map((f) => audioService.getSongFromFile(f)).toList();
              if (songList.isNotEmpty) {
                await audioService.addSongsToQueue(songList);
              }
            },
          ),
          SongMenuOption(
            icon: Icons.edit_rounded,
            title: 'Edit playlist',
            color: accentColor,
            onTap: () {
              _showEditPlaylistDialog(playlist);
            },
          ),
          SongMenuOption(
            icon: Icons.sort_rounded,
            title: 'Sort',
            color: accentColor,
            onTap: _showSortSheet,
          ),
          SongMenuOption(
            icon: Icons.delete_outline_rounded,
            title: 'Delete playlist',
            color: Colors.red.shade400,
            onTap: () {
              _showDeletePlaylistDialog(playlist);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showEditPlaylistDialog(CustomPlaylist playlist) async {
    final audioService = context.read<AudioPlayerService>();
    debugPrint('_showEditPlaylistDialog: called for ${playlist.name}, artworkPath=${playlist.artworkPath}');
    
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return CreatePlaylistDialog(
          initialName: playlist.name,
          initialArtworkPath: playlist.artworkPath,
          initialColor: playlist.artworkColor is int ? playlist.artworkColor : null,
          titleText: 'Edit Playlist',
          actionText: 'Save',
          onSubmit: (name, artworkPath, clearArtwork, color) async {
            debugPrint('_showEditPlaylistDialog onSubmit: name=$name, artworkPath=$artworkPath, clearArtwork=$clearArtwork');
            await audioService.updateCustomPlaylist(
              playlist.id,
              name: name,
              artworkPath: artworkPath,
              clearArtwork: clearArtwork,
              artworkColor: color,
            );
            debugPrint('_showEditPlaylistDialog: after update, artworkPath=${audioService.getCustomPlaylist(playlist.id)?.artworkPath}');
            if (mounted) {
              setState(() {});
              VoxelToast.show(
                context,
                'Playlist updated',
                icon: Icons.check_rounded,
              );
            }
          },
        );
      },
    );
  }

  Future<void> _showDeletePlaylistDialog(CustomPlaylist playlist) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.grey[900],
        title: const Text('Delete Playlist?',
            style: TextStyle(color: Colors.white)),
        content: Text(
          'Are you sure you want to delete "${playlist.name}"? This action cannot be undone.',
          style: TextStyle(color: Colors.grey[300]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: Colors.grey[400])),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Delete', style: TextStyle(color: Colors.red.shade400)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      final audioService = context.read<AudioPlayerService>();
      await audioService.deleteCustomPlaylist(playlist.id);
      if (mounted) Navigator.of(context).pop();
    }
  }
}

// Optimized song tile widget for better performance
class _OptimizedSongTile extends StatefulWidget {
  final File file;
  final AudioPlayerService audioService;
  final SongMetadataCache metadataCache;
  final Color? playlistColor;
  final VoidCallback onTap;
  final VoidCallback onMoreTap;

  const _OptimizedSongTile({
    super.key,
    required this.file,
    required this.audioService,
    required this.metadataCache,
    required this.playlistColor,
    required this.onTap,
    required this.onMoreTap,
  });

  @override
  State<_OptimizedSongTile> createState() => _OptimizedSongTileState();
}

class _OptimizedSongTileState extends State<_OptimizedSongTile>
    with AutomaticKeepAliveClientMixin {
  late Song _cachedSong;
  bool _isPlaying = false;
  StreamSubscription? _mediaSubscription;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _cachedSong = widget.metadataCache.createSongFromFile(widget.file);
    _updatePlayingState();
    _mediaSubscription = widget.audioService.currentMediaStream.listen(_onMediaChanged);
  }

  @override
  void didUpdateWidget(_OptimizedSongTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    _cachedSong = widget.metadataCache.createSongFromFile(widget.file);
  }

  @override
  void dispose() {
    _mediaSubscription?.cancel();
    super.dispose();
  }

  void _updatePlayingState() {
    final currentMedia = widget
        .audioService.player.sequenceState?.currentSource?.tag as MediaItem?;
    final newIsPlaying = currentMedia?.id == widget.file.path;
    if (_isPlaying != newIsPlaying) {
      if (mounted) {
        setState(() {
          _isPlaying = newIsPlaying;
        });
      }
    }
  }

  void _onMediaChanged(MediaItem? media) {
    _updatePlayingState();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 24, right: 8),
      horizontalTitleGap: 14,
      leading: _buildAlbumArt(),
      title: Text(
        _cachedSong.title,
        style: TextStyle(
          color: _isPlaying 
              ? Theme.of(context).colorScheme.primary 
              : Colors.white,
          fontWeight: _isPlaying ? FontWeight.w500 : FontWeight.normal,
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        _cachedSong.artist,
        style: TextStyle(color: Colors.grey.shade400),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        icon: Icon(Icons.more_vert, color: Colors.grey[400]),
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
        onPressed: widget.onMoreTap,
      ),
      onTap: widget.onTap,
      onLongPress: () {
        final settings = Provider.of<SettingsModel>(context, listen: false);
        if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
          HapticFeedback.mediumImpact();
        }
        widget.onMoreTap();
      },
    );
  }

  Widget _buildAlbumArt() {
    if (_cachedSong.albumArt.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.file(
          File(_cachedSong.albumArt),
          width: 50,
          height: 50,
          fit: BoxFit.cover,
          cacheWidth: 150,
          cacheHeight: 150,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, __, ___) => _buildFallbackIcon(),
        ),
      );
    }
    return _buildFallbackIcon();
  }

  Widget _buildFallbackIcon() {
    final Color baseColor = widget.playlistColor ?? Colors.deepPurple.shade400;
    return Container(
      height: 50,
      width: 50,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(5),
        color: baseColor.withOpacity(0.2),
      ),
      child: Center(
        child: Icon(
          _isPlaying ? Icons.play_arrow_rounded : Icons.music_note_rounded,
          color: baseColor,
          size: 24,
        ),
      ),
    );
  }
}

// _ApplyableMetadataItem has been moved to lib/widgets/applyable_metadata_item.dart
