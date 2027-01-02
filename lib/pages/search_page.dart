import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../utils/artist_utils.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../services/audio_service.dart';
import 'package:just_audio_background/just_audio_background.dart';
import '../services/radio_browser_service.dart';
import '../services/itunes_service.dart';
import '../services/song_metadata_cache.dart';
import '../services/radio_playback_guard.dart';
import '../models/radio_station.dart';
import '../models/song.dart';
import '../models/settings_model.dart';
import 'artist_page.dart';
import 'dart:io';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import '../widgets/voxel_toast.dart';
import '../widgets/song_menu_sheet.dart';
import '../widgets/bouncy_tab_bar.dart';
import '../widgets/radio_menu_sheet.dart';
import '../services/artwork_validator.dart';
import 'dart:convert';
// _isValidArtwork has been replaced by global isValidArtwork from services/artwork_validator.dart

class RecentSearchItem {
  final String title;
  final String? subtitle;
  final String? artwork;
  final String type;

  RecentSearchItem({
    required this.title,
    this.subtitle,
    this.artwork,
    this.type = 'query',
  });

  Map<String, dynamic> toJson() => {
        'title': title,
        'subtitle': subtitle,
        'artwork': artwork,
        'type': type,
      };

  factory RecentSearchItem.fromJson(Map<String, dynamic> json) => RecentSearchItem(
        title: json['title'] as String? ?? '',
        subtitle: json['subtitle'] as String?,
        artwork: json['artwork'] as String?,
        type: json['type'] as String? ?? 'query',
      );

  factory RecentSearchItem.fromString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final data = jsonDecode(trimmed) as Map<String, dynamic>;
        return RecentSearchItem.fromJson(data);
      } catch (_) {}
    }
    return RecentSearchItem(title: raw);
  }

  String toRawString() => jsonEncode(toJson());
}

// Helper for Cupertino-style page transitions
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

class _LocalSongResult {
  final File file;
  final Song song;

  const _LocalSongResult({required this.file, required this.song});
}

class _LocalArtistResult {
  final String artistName;
  final List<File> files;
  final String artworkPath;

  const _LocalArtistResult({
    required this.artistName,
    required this.files,
    required this.artworkPath,
  });
}

class SearchPage extends StatefulWidget {
  final ValueChanged<bool>? onSearchUiStateChanged;

  const SearchPage({super.key, this.onSearchUiStateChanged});

  @override
  State<SearchPage> createState() => SearchPageState();
}

class SearchPageState extends State<SearchPage>
    with SingleTickerProviderStateMixin {
  // Pre-computed colors to avoid withOpacity allocations on every build
  static const Color _splashColor = Color(0x0AFFFFFF); // white @ 0.04
  static const Color _highlightColor = Color(0x08FFFFFF); // white @ 0.03
  static const Color _searchBorderFocused =
      Color(0xCCA855F7); // deepPurple400 @ 0.8
  static const Color _searchBorderIdle = Color(0x12FFFFFF); // white @ 0.07
  static const Color _searchShadow = Color(0x664C1D95); // deepPurple900 @ 0.4
  static const Color _categoryIconColor = Color(0x24FFFFFF); // white @ 0.14
  String _query = '';
  late TabController _tabController;
  double? _dragStartX;
  double _dragDistanceX = 0.0;
  List<RadioStation> _stations = [];
  List<ITunesTrack> _tracks = [];
  List<ITunesArtist> _itunesArtists = [];
  List<_LocalSongResult> _localSongs = [];
  List<_LocalArtistResult> _localArtists = [];
  bool _loading = false;
  Timer? _debounceTimer;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ITunesService _itunesService = ITunesService();
  final RadioBrowserService _radioService = RadioBrowserService();
  final SongMetadataCache _metadataCache = SongMetadataCache();
  List<RecentSearchItem> _recentSearches = [];
  String? _appDocumentsPath;
  bool _isScrollingVertically = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
        length: 4,
        vsync: this,
        animationDuration: const Duration(milliseconds: 250));
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging && mounted) {
        setState(() {});
      }
    });
    _metadataCache.initialize();
    _loadAppDocumentsPath();
    _metadataCache.artworkVersion.addListener(_onArtworkUpdated);
    _searchFocus.addListener(_onFocusChanged);
    _loadRecentSearches();
  }

  Set<String> _existingArtistImages = const {};
  final Map<String, String?> _onlineArtistPortraitUrls = {};
  final Set<String> _fetchingArtistPortraits = {};

  Future<void> _ensureOnlineArtistPortrait(ITunesArtist artist) async {
    final name = artist.artistName.trim();
    if (name.isEmpty) return;
    final key = name.toLowerCase();
    if (_onlineArtistPortraitUrls.containsKey(key) ||
        _fetchingArtistPortraits.contains(key)) {
      return;
    }
    _fetchingArtistPortraits.add(key);
    try {
      final url = await _itunesService.fetchArtistPortraitUrl(
        artistName: name,
        artistLinkUrl: artist.artistLinkUrl,
      );
      if (url == null || url.isEmpty) {
        _onlineArtistPortraitUrls[key] = null;
        return;
      }
      _onlineArtistPortraitUrls[key] = url;
      if (mounted) {
        setState(() {});
      }
      final appPath = _appDocumentsPath;
      if (appPath != null && appPath.isNotEmpty) {
        final safeName = name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
        final fileName = 'artist_img_$safeName.jpg';
        final filePath = '$appPath/$fileName';
        if (!_existingArtistImages.contains(fileName)) {
          final resp = await http.get(Uri.parse(url));
          if (resp.statusCode >= 200 &&
              resp.statusCode < 300 &&
              resp.bodyBytes.isNotEmpty) {
            await File(filePath).writeAsBytes(resp.bodyBytes);
            if (mounted) {
              setState(() {
                _existingArtistImages = {..._existingArtistImages, fileName};
              });
            }
          }
        }
      }
    } catch (_) {
      _onlineArtistPortraitUrls.putIfAbsent(key, () => null);
    } finally {
      _fetchingArtistPortraits.remove(key);
    }
  }

  void _onArtworkUpdated() {
    _refreshExistingArtistImages();
  }

  Future<void> _refreshExistingArtistImages() async {
    final appPath = _appDocumentsPath;
    if (appPath == null || appPath.isEmpty) return;
    final existing = <String>{};
    try {
      await for (final entity in Directory(appPath).list(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (name.startsWith('artist_img_') && name.endsWith('.jpg')) {
          existing.add(name);
        }
      }
    } catch (_) {}
    if (mounted) {
      setState(() => _existingArtistImages = existing);
    }
  }

  Future<void> _loadAppDocumentsPath() async {
    final directory = await getApplicationDocumentsDirectory();
    final existing = <String>{};
    try {
      await for (final entity in directory.list(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (name.startsWith('artist_img_') && name.endsWith('.jpg')) {
          existing.add(name);
        }
      }
    } catch (_) {}
    if (!mounted) {
      _appDocumentsPath = directory.path;
      _existingArtistImages = existing;
      return;
    }
    setState(() {
      _appDocumentsPath = directory.path;
      _existingArtistImages = existing;
    });
  }

  bool _wasFocused = false;
  bool _searchUiNotifyScheduled = false;

  bool get isSearchBarEnabled => _searchFocus.hasFocus || _query.isNotEmpty;

  void _emitSearchUiState() {
    widget.onSearchUiStateChanged?.call(isSearchBarEnabled);
  }

  void _scheduleSearchUiStateSync() {
    if (_searchUiNotifyScheduled) return;
    _searchUiNotifyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchUiNotifyScheduled = false;
      if (!mounted) return;
      _emitSearchUiState();
    });
  }

  void _onFocusChanged() {
    final isFocused = _searchFocus.hasFocus;
    if (isFocused != _wasFocused) {
      _wasFocused = isFocused;
      if (mounted) setState(() {});
      _scheduleSearchUiStateSync();
    }
  }

  Future<void> _loadRecentSearches() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final List<String> rawList = prefs.getStringList('recent_searches') ?? <String>[];
    final List<RecentSearchItem> parsed = rawList.map((raw) => RecentSearchItem.fromString(raw)).toList();
    setState(() {
      _recentSearches = parsed;
    });
  }

  Future<void> _saveRecentSearch({
    required String title,
    String? subtitle,
    String? artwork,
    String type = 'query',
  }) async {
    final q = title.trim();
    if (q.isEmpty) return;

    final newItem = RecentSearchItem(
      title: q,
      subtitle: subtitle,
      artwork: artwork,
      type: type,
    );

    final filtered = _recentSearches
        .where((item) => item.title.toLowerCase() != q.toLowerCase())
        .toList();

    final updated = <RecentSearchItem>[newItem, ...filtered].take(8).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'recent_searches',
      updated.map((item) => item.toRawString()).toList(),
    );

    if (!mounted) return;
    setState(() => _recentSearches = List<RecentSearchItem>.from(updated));
  }

  Future<void> _removeRecentSearch(RecentSearchItem item) async {
    final updated =
        _recentSearches.where((i) => i.title != item.title).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      'recent_searches',
      updated.map((i) => i.toRawString()).toList(),
    );
    if (!mounted) return;
    setState(() => _recentSearches = List<RecentSearchItem>.from(updated));
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _metadataCache.artworkVersion.removeListener(_onArtworkUpdated);
    _tabController.dispose();
    _searchFocus.removeListener(_onFocusChanged);
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<RadioStation> _searchLocalRadios(String query, AudioPlayerService audioService) {
    if (query.trim().isEmpty) return [];
    final q = query.trim().toLowerCase();
    final allRadios = audioService.allRadios;
    return allRadios.where((r) {
      if (audioService.isRadioHidden(r.id)) return false;
      return _fuzzyMatch(q, r.name) ||
          _fuzzyMatch(q, r.genre) ||
          _fuzzyMatch(q, r.country);
    }).toList();
  }

  Future<void> _runSearch(String query) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty || !mounted) return;
    final audioService = context.read<AudioPlayerService>();
    final localSongs = _searchLocalSongs(q, audioService);
    final localArtists = _searchLocalArtists(q, audioService);
    final localRadios = _searchLocalRadios(q, audioService);

    setState(() => _loading = true);
    try {
      final results = await Future.wait([
        _itunesService.searchTracks(term: q, limit: 8),
        _itunesService.searchArtists(term: q, limit: 5),
        _radioService.searchStations(query: q, limit: 15),
        _radioService.fetchStations(genre: q, limit: 15),
      ]);
      if (!mounted) return;

      final remoteByName = results[2] as List<RadioStation>;
      final remoteByGenre = results[3] as List<RadioStation>;
      final combinedStations = <RadioStation>[];
      final seenIds = <String>{};

      for (final station in [...localRadios, ...remoteByName, ...remoteByGenre]) {
        if (!audioService.isRadioHidden(station.id) && seenIds.add(station.id)) {
          combinedStations.add(station);
        }
      }

      setState(() {
        _tracks = results[0] as List<ITunesTrack>;
        _itunesArtists = results[1] as List<ITunesArtist>;
        _stations = combinedStations;
        _localSongs = localSongs;
        _localArtists = localArtists;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stations = localRadios;
        _localSongs = localSongs;
        _localArtists = localArtists;
        _loading = false;
      });
    }
  }

  void _onSearchChanged(String value) {
    _debounceTimer?.cancel();
    if (value.trim().isNotEmpty) {
      setState(() => _query = value);
      _scheduleSearchUiStateSync();
      _debounceTimer =
          Timer(const Duration(milliseconds: 450), () => _runSearch(value));
    } else {
      setState(() {
        _query = value;
        _tracks = [];
        _itunesArtists = [];
        _localSongs = [];
        _localArtists = [];
        _stations = [];
        _loading = false;
      });
      _scheduleSearchUiStateSync();
      _tabController.animateTo(0);
    }
  }

  void _searchCategory(String genre) {
    _saveRecentSearch(title: genre, subtitle: 'Category', type: 'query');
    _searchController.value = TextEditingValue(
      text: genre,
      selection: TextSelection.collapsed(offset: genre.length),
    );
    setState(() => _query = genre);
    _debounceTimer?.cancel();
    _runSearch(genre);
    _searchFocus.unfocus();
    _scheduleSearchUiStateSync();
  }

  // Normalize: lowercase, strip punctuation, collapse spaces
  String _normalize(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9\s]"), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  List<String> _splitArtistNames(String rawArtist) {
    var trimmed = rawArtist.trim();
    
    // Remove common video/audio suffixes from the artist name
    trimmed = trimmed.replaceAll(
      RegExp(r'\s*[\(\[]\s*(?:official\s+)?(?:lyric\s+|music\s+)?(?:video|audio|visualizer)\s*[\)\]]', caseSensitive: false),
      '',
    ).trim();
    // Also remove loose "official lyric video", "official video", etc.
    trimmed = trimmed.replaceAll(
      RegExp(r'\b(?:official\s+)?(?:lyric\s+|music\s+)?(?:video|audio|visualizer)\b', caseSensitive: false),
      '',
    ).trim();

    if (trimmed.isEmpty || trimmed.toLowerCase() == 'unknown artist') {
      return const [];
    }

    final seen = <String>{};
    final artists = ArtistUtils.splitArtists(trimmed)
        .map((a) {
          var cleaned = a.trim();
          // Remove leading/trailing brackets, parentheses, and punctuation
          cleaned = cleaned.replaceAll(
            RegExp(r'^[\s\(\[\{]+|[\s\)\]\}\.,;:!]+$'),
            '',
          );
          return cleaned;
        })
        .where((a) => a.isNotEmpty)
        .where((a) => seen.add(_normalize(a)))
        .toList();

    return artists;
  }

  List<String> _extractFeaturedArtistsFromTitle(String title) {
    final featured = <String>[];
    final bracketedFeat = RegExp(
      r'\((?:feat\.?|ft\.?)\s+([^\)]+)\)|\[(?:feat\.?|ft\.?)\s+([^\]]+)\]',
      caseSensitive: false,
    );

    for (final match in bracketedFeat.allMatches(title)) {
      final names = (match.group(1) ?? match.group(2) ?? '').trim();
      if (names.isEmpty) continue;
      featured.addAll(_splitArtistNames(names));
    }

    final inlineFeat =
        RegExp(r'\b(?:feat\.?|ft\.?)\s+(.+)$', caseSensitive: false)
            .firstMatch(title)
            ?.group(1)
            ?.trim();
    if (inlineFeat != null && inlineFeat.isNotEmpty) {
      featured.addAll(_splitArtistNames(inlineFeat));
    }

    return featured;
  }

  String _primaryArtistName(String rawArtist) {
    final split = _splitArtistNames(rawArtist);
    if (split.isNotEmpty) return split.first;
    final fallback = rawArtist.trim();
    return fallback.isEmpty ? 'Unknown Artist' : fallback;
  }

  List<File> _libraryFiles(AudioPlayerService audioService) {
    final seen = <String>{};
    final files = <File>[];

    for (final entry in audioService.allPlaylists) {
      for (final file in entry.value) {
        if (seen.add(file.path)) {
          files.add(file);
        }
      }
    }

    return files;
  }

  List<_LocalSongResult> _searchLocalSongs(
    String query,
    AudioPlayerService audioService,
  ) {
    final matches = <_LocalSongResult>[];
    for (final file in _libraryFiles(audioService)) {
      final song = _metadataCache.createSongFromFile(file);
      if (_fuzzyMatch(query, song.title) ||
          _fuzzyMatch(query, song.artist) ||
          _fuzzyMatch(query, song.album)) {
        matches.add(_LocalSongResult(file: file, song: song));
      }
    }

    matches.sort((a, b) =>
        a.song.title.toLowerCase().compareTo(b.song.title.toLowerCase()));
    return matches.take(20).toList(growable: false);
  }

  List<_LocalArtistResult> _searchLocalArtists(
    String query,
    AudioPlayerService audioService,
  ) {
    final grouped = <String, List<File>>{};
    final artworkForArtist = <String, String>{};

    for (final file in _libraryFiles(audioService)) {
      final song = _metadataCache.createSongFromFile(file);
      final artists = {
        ..._splitArtistNames(song.artist),
        ..._extractFeaturedArtistsFromTitle(song.title),
      };
      if (artists.isEmpty) continue;

      for (final artist in artists) {
        if (!_fuzzyMatch(query, artist)) continue;
        grouped.putIfAbsent(artist, () => []).add(file);

        if (!artworkForArtist.containsKey(artist) && song.albumArt.isNotEmpty) {
          artworkForArtist[artist] = song.albumArt;
        }
      }
    }

    final artists = grouped.entries
        .map(
          (entry) => _LocalArtistResult(
            artistName: entry.key,
            files: entry.value,
            artworkPath: artworkForArtist[entry.key] ?? '',
          ),
        )
        .toList();

    artists.sort((a, b) =>
        a.artistName.toLowerCase().compareTo(b.artistName.toLowerCase()));
    return artists.take(12).toList(growable: false);
  }

  String _songKey(String title, String artist) =>
      '${_normalize(title)}|${_normalize(artist)}';

  String _artistKey(String artistName) => _normalize(artistName);

  String? _cachedArtistImagePath(String artistName) {
    final appPath = _appDocumentsPath;
    if (appPath == null || appPath.isEmpty) return null;
    final safeName = artistName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    final overridePrefix = 'artist_img_${safeName}_';
    String? latestOverride;
    for (final name in _existingArtistImages) {
      if (name.startsWith(overridePrefix) && name.endsWith('.jpg')) {
        final suffix = name.substring(overridePrefix.length, name.length - 4);
        if (RegExp(r'^\d+$').hasMatch(suffix)) {
          if (latestOverride == null || name.compareTo(latestOverride) > 0) {
            latestOverride = name;
          }
        }
      }
    }
    if (latestOverride != null) return '$appPath/$latestOverride';
    final fileName = 'artist_img_$safeName.jpg';
    if (!_existingArtistImages.contains(fileName)) return null;
    return '$appPath/$fileName';
  }

  List<ITunesTrack> _mergedOnlineTracks() {
    final localKeys =
        _localSongs.map((s) => _songKey(s.song.title, s.song.artist)).toSet();
    final seen = <String>{};

    return _tracks.where((track) {
      final key = _songKey(track.trackName, track.artistName);
      if (localKeys.contains(key)) return false;
      if (!seen.add(key)) return false;
      return true;
    }).toList(growable: false);
  }

  List<ITunesArtist> _mergedOnlineArtists() {
    final localKeys =
        _localArtists.map((a) => _artistKey(a.artistName)).toSet();
    final seen = <String>{};

    return _itunesArtists.where((artist) {
      final key = _artistKey(artist.artistName);
      if (localKeys.contains(key)) return false;
      if (!seen.add(key)) return false;
      return true;
    }).toList(growable: false);
  }

  // Fuzzy match: exact normalized contains OR every word in [query] found in [target]
  bool _fuzzyMatch(String query, String target) {
    final q = _normalize(query);
    final t = _normalize(target);
    if (q.isEmpty || t.isEmpty) return false;
    if (t.contains(q) || q.contains(t)) return true;
    final words = q.split(' ').where((w) => w.length > 1).toList();
    return words.isNotEmpty && words.every((w) => t.contains(w));
  }

  void _playLocalMatch(ITunesTrack track, AudioPlayerService audioService) {
    final offlineSongs = audioService.getPlaylistSongs('offline');
    File? exactMatch;
    File? fuzzyMatch;
    for (final file in offlineSongs) {
      final song = _metadataCache.createSongFromFile(file);
      if (_normalize(song.title) == _normalize(track.trackName)) {
        exactMatch = file;
        break;
      }
      if (fuzzyMatch == null && _fuzzyMatch(track.trackName, song.title)) {
        fuzzyMatch = file;
      }
    }
    final match = exactMatch ?? fuzzyMatch;
    if (match != null) {
      audioService.playFileInContext(match, offlineSongs);
    } else {
      _showSnackBar('Not in your library');
    }
  }

  void _navigateToArtist(ITunesArtist artist, AudioPlayerService audioService) {
    final allFiles = _libraryFiles(audioService);
    final artistFiles = <File>[];
    String? artwork;
    for (final file in allFiles) {
      final song = _metadataCache.createSongFromFile(file);
      final artists = [
        ..._splitArtistNames(song.artist),
        ..._extractFeaturedArtistsFromTitle(song.title),
      ];
      final matchesArtist =
          artists.any((name) => _fuzzyMatch(artist.artistName, name));
      if (matchesArtist) {
        artistFiles.add(file);
        if (artwork == null && song.albumArt.isNotEmpty) {
          artwork = song.albumArt;
        }
      }
    }
    artwork ??= _cachedArtistImagePath(artist.artistName) ??
        _onlineArtistPortraitUrls[artist.artistName.toLowerCase()];
    _saveRecentSearch(
      title: artist.artistName,
      subtitle: artist.primaryGenre.isNotEmpty ? artist.primaryGenre : 'Artist',
      artwork: artwork,
      type: 'artist',
    );
    // Always navigate — ArtistPage handles empty library gracefully
    pushMaterialPage(
        context,
        ArtistPage(
          artistName: artist.artistName,
          songs: artistFiles,
          artistArtwork: artwork,
          initialArtistInfo: artist.artistId != 0 ? artist : null,
        ));
  }

  void _showSnackBar(String message) {
    if (!mounted) return;

    final bottomPad = MediaQuery.of(context).padding.bottom + 8.0;
    VoxelToast.show(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();

    final bottomPad = MediaQuery.of(context).padding.bottom + 8.0;

    return Scaffold(
      appBar: AppBar(
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: false,
        titleSpacing: 0,
        toolbarHeight:
            (_searchFocus.hasFocus || _query.isNotEmpty) ? 0.0 : 68.0,
        title: (_searchFocus.hasFocus || _query.isNotEmpty)
            ? null
            : const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 0, 8),
                child: Text(
                  'Search',
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
              ),
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(
              (_searchFocus.hasFocus || _query.isNotEmpty) ? 136 : 124),
          child: Container(
            color: Theme.of(context).colorScheme.surface,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  height:
                      (_searchFocus.hasFocus || _query.isNotEmpty) ? 12.0 : 0.0,
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ClipRect(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeInOut,
                        width: (_searchFocus.hasFocus || _query.isNotEmpty)
                            ? 44.0
                            : 0.0,
                        child: GestureDetector(
                          onTap: handleBack,
                          behavior: HitTestBehavior.opaque,
                          child: const SizedBox(
                            width: 44,
                            child: Center(
                              child: Padding(
                                padding: EdgeInsets.only(bottom: 8),
                                child: Icon(
                                  Icons.arrow_back_ios_new_rounded,
                                  size: 22,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: _buildSearchBar(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _buildTabBar(),
              ],
            ),
          ),
        ),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (details) {
          _dragStartX = details.globalPosition.dx;
          _dragDistanceX = 0.0;
        },
        onHorizontalDragUpdate: (details) {
          _dragDistanceX += details.delta.dx;
        },
        onHorizontalDragEnd: (details) {
          if (_dragStartX != null) {
            final screenWidth = MediaQuery.of(context).size.width;
            // Respect Android system edge back gestures (first 32dp from left or right edge)
            if (_dragStartX! < 32.0 || _dragStartX! > screenWidth - 32.0) {
              return;
            }
          }

          final vx = details.primaryVelocity ?? 0;
          final current = _tabController.index;
          final maxIndex = _tabController.length - 1;

          // Dual check: flick velocity OR drag displacement
          final isFlickLeft = vx < -120.0 || _dragDistanceX < -35.0;
          final isFlickRight = vx > 120.0 || _dragDistanceX > 35.0;

          int next = current;
          if (isFlickLeft && current < maxIndex) {
            next = current + 1;
          } else if (isFlickRight && current > 0) {
            next = current - 1;
          }

          if (next != current) {
            _tabController.animateTo(
              next,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeInOutCubic,
            );
          }
        },
        child: TabBarView(
          controller: _tabController,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            _buildAllTab(audioService, bottomPad),
            _buildArtistsTab(audioService, bottomPad),
            _buildSongsTab(audioService, bottomPad),
            _buildRadioTab(audioService, bottomPad),
          ],
        ),
      ),
    );
  }

  /// Called by [_MusicAppState] when the hardware/gesture back is pressed.
  /// Returns true if the back was handled (search cleared), false otherwise.
  bool handleBack() {
    if (_query.isNotEmpty) {
      FocusScope.of(context).unfocus();
      _searchController.clear();
      _onSearchChanged('');
      return true;
    }
    if (_searchFocus.hasFocus) {
      FocusScope.of(context).unfocus();
      _tabController.animateTo(0);
      return true;
    }
    return false;
  }

  // ── Recent searches ───────────────────────────────────────────────────────

  bool _isRecentSearchItemPlaying(RecentSearchItem item, AudioPlayerService audioService) {
    final currentRadio = audioService.currentRadioStation;
    if (currentRadio != null) {
      if (_normalize(currentRadio.name) == _normalize(item.title)) {
        return true;
      }
    }

    final currentMedia =
        audioService.player.sequenceState?.currentSource?.tag as MediaItem?;
    if (currentMedia != null) {
      final mediaTitle = _normalize(currentMedia.title);
      final itemTitle = _normalize(item.title);
      if (mediaTitle.isNotEmpty && mediaTitle == itemTitle) {
        return true;
      }
    }

    return false;
  }

  List<Widget> _buildRecentSearches(AudioPlayerService audioService) {
    final scheme = Theme.of(context).colorScheme;

    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Recent Searches',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                  letterSpacing: -0.2,
                ),
              ),
              GestureDetector(
                onTap: () async {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.remove('recent_searches');
                  if (!mounted) return;
                  setState(() => _recentSearches = <RecentSearchItem>[]);
                },
                child: Text(
                  'Clear',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: scheme.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final item = _recentSearches[index];
            final isPlaying = _isRecentSearchItemPlaying(item, audioService);

            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () {
                    _searchController.value = TextEditingValue(
                      text: item.title,
                      selection: TextSelection.collapsed(offset: item.title.length),
                    );
                    setState(() => _query = item.title);
                    _scheduleSearchUiStateSync();
                    _debounceTimer?.cancel();
                    _runSearch(item.title);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        _buildRecentSearchArtwork(item, scheme, isPlaying),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                item.title,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: isPlaying ? FontWeight.w700 : FontWeight.w600,
                                  color: isPlaying ? scheme.primary : scheme.onSurface,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                _resolveSubtitle(item),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: () => _removeRecentSearch(item),
                          behavior: HitTestBehavior.opaque,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
          childCount: _recentSearches.length,
        ),
      ),
    ];
  }

  String? _resolveArtworkPath(RecentSearchItem item) {
    final art = item.artwork;
    if (art != null && art.isNotEmpty) {
      if (art.startsWith('http://') || art.startsWith('https://')) {
        return art;
      }
      final cleanPath = art.startsWith('file://') ? Uri.parse(art).path : art;
      if (File(cleanPath).existsSync()) {
        return cleanPath;
      }
    }

    // 1. Try resolving cached artist image
    final artistImage = _cachedArtistImagePath(item.title);
    if (artistImage != null && File(artistImage).existsSync()) {
      return artistImage;
    }

    // 2. Try resolving from library songs / artists
    try {
      final audioService = context.read<AudioPlayerService>();
      final files = _libraryFiles(audioService);
      for (final file in files) {
        final song = _metadataCache.createSongFromFile(file);
        if (song.albumArt.isNotEmpty) {
          final artPath = song.albumArt.startsWith('file://')
              ? Uri.parse(song.albumArt).path
              : song.albumArt;
          if (artPath.startsWith('http://') ||
              artPath.startsWith('https://') ||
              File(artPath).existsSync()) {
            if (_fuzzyMatch(song.title, item.title)) {
              return artPath;
            }
            if (_splitArtistNames(song.artist).any((a) => _fuzzyMatch(a, item.title))) {
              return artPath;
            }
          }
        }
      }
    } catch (_) {}

    return null;
  }

  String _resolveSubtitle(RecentSearchItem item) {
    if (item.subtitle != null && item.subtitle!.isNotEmpty) {
      return item.subtitle!;
    }
    try {
      final audioService = context.read<AudioPlayerService>();
      final files = _libraryFiles(audioService);
      for (final file in files) {
        final song = _metadataCache.createSongFromFile(file);
        if (_fuzzyMatch(song.title, item.title)) {
          return song.artist.isNotEmpty ? song.artist : 'Song';
        }
        if (_splitArtistNames(song.artist).any((a) => _fuzzyMatch(a, item.title))) {
          return 'Artist';
        }
      }
    } catch (_) {}

    return item.type == 'artist'
        ? 'Artist'
        : item.type == 'radio'
            ? 'Radio Station'
            : item.type == 'song'
                ? 'Song'
                : 'Search history';
  }

  Widget _buildRecentSearchArtwork(RecentSearchItem item, ColorScheme scheme, bool isPlaying) {
    const double size = 54.0;
    final resolvedSub = _resolveSubtitle(item);
    final double radius = (item.type == 'artist' || resolvedSub == 'Artist')
        ? size / 2
        : ((item.type == 'radio' || resolvedSub == 'Radio Station') ? 18.0 : 12.0);

    final artPath = _resolveArtworkPath(item);
    if (artPath != null && artPath.isNotEmpty) {
      if (artPath.startsWith('http://') || artPath.startsWith('https://')) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: CachedNetworkImage(
            imageUrl: artPath,
            width: size,
            height: size,
            fit: BoxFit.cover,
            memCacheWidth: 200,
            memCacheHeight: 200,
            placeholder: (_, __) => Container(
              width: size,
              height: size,
              color: scheme.surfaceContainerHigh,
            ),
            errorWidget: (_, __, ___) =>
                _fallbackArtworkIcon(item, scheme, size, radius, isPlaying),
          ),
        );
      } else {
        final cleanPath =
            artPath.startsWith('file://') ? Uri.parse(artPath).path : artPath;
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Image.file(
            File(cleanPath),
            width: size,
            height: size,
            cacheWidth: 168,
            cacheHeight: 168,
            filterQuality: FilterQuality.low,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) =>
                _fallbackArtworkIcon(item, scheme, size, radius, isPlaying),
          ),
        );
      }
    }

    return _fallbackArtworkIcon(item, scheme, size, radius, isPlaying);
  }

  Widget _fallbackArtworkIcon(
    RecentSearchItem item,
    ColorScheme scheme,
    double size,
    double radius,
    bool isPlaying,
  ) {
    IconData iconData = isPlaying ? Icons.play_arrow_rounded : Icons.history_rounded;
    final resolvedSub = _resolveSubtitle(item);
    if (!isPlaying) {
      if (item.type == 'artist' || resolvedSub == 'Artist') {
        iconData = Icons.person_rounded;
      } else if (item.type == 'radio' || resolvedSub == 'Radio Station') {
        iconData = Icons.radio_rounded;
      } else if (item.type == 'song' || resolvedSub != 'Search history') {
        iconData = Icons.music_note_rounded;
      }
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isPlaying
            ? scheme.primary.withValues(alpha: 0.2)
            : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: Icon(
        iconData,
        size: 24,
        color: isPlaying
            ? scheme.primary
            : scheme.onSurfaceVariant.withValues(alpha: 0.7),
      ),
    );
  }

  // ── Tab bar ───────────────────────────────────────────────────────────────

  Widget _buildTabBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: BouncyMorphingTabBar(
        controller: _tabController,
        tabs: const ['All', 'Artists', 'Songs', 'Radio'],
        selectedIndex: _tabController.index,
        onTabChanged: (index) {
          setState(() {});
        },
      ),
    );
  }

  // ── Tab content ───────────────────────────────────────────────────────────

  Widget _buildAllTab(AudioPlayerService audioService, double bottomPad) {
    final mergedArtistsOnline = _mergedOnlineArtists();
    final mergedSongsOnline = _mergedOnlineTracks();

    return NotificationListener<ScrollStartNotification>(
      onNotification: (_) {
        if (_searchFocus.hasFocus) _searchFocus.unfocus();
        return false;
      },
      child: CustomScrollView(
        slivers: [
          if (_query.isEmpty && _searchFocus.hasFocus) ...[
            if (_recentSearches.isNotEmpty)
              ..._buildRecentSearches(audioService)
            else
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Text(
                    'Search for artists, songs or radio',
                    style: TextStyle(color: Colors.grey[600], fontSize: 14),
                  ),
                ),
              ),
          ],
          if (_query.isEmpty && !_searchFocus.hasFocus) ...[
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: Text(
                  'Browse',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.95,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) => _buildCategoryCard(index),
                  childCount: _categories.length,
                ),
              ),
            ),
          ],
          if (_loading) _buildLoadingSliver(),
          if (_query.isNotEmpty && !_loading) ...[
            if (_localArtists.isNotEmpty || mergedArtistsOnline.isNotEmpty) ...[
              _sectionHeader('Artists'),
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (index < _localArtists.length) {
                      return _buildLocalArtistRow(
                          _localArtists[index], audioService);
                    }
                    final onlineIndex = index - _localArtists.length;
                    if (onlineIndex >= 0 && onlineIndex < mergedArtistsOnline.length) {
                      return _buildArtistRow(
                          mergedArtistsOnline[onlineIndex], audioService);
                    }
                    return const SizedBox.shrink();
                  },
                  childCount: _localArtists.length + mergedArtistsOnline.length,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 8)),
            ],
            if (_localSongs.isNotEmpty || mergedSongsOnline.isNotEmpty) ...[
              _sectionHeader('Songs'),
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (index < _localSongs.length) {
                      return _buildLocalSongRow(
                          _localSongs[index], audioService);
                    }
                    final onlineIndex = index - _localSongs.length;
                    if (onlineIndex >= 0 && onlineIndex < mergedSongsOnline.length) {
                      return _buildSongRow(
                          mergedSongsOnline[onlineIndex], audioService);
                    }
                    return const SizedBox.shrink();
                  },
                  childCount: _localSongs.length + mergedSongsOnline.length,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 8)),
            ],
            if (_stations.isNotEmpty) ...[
              _sectionHeader('Radio Stations'),
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (index >= _stations.length) return const SizedBox.shrink();
                    return _buildStationRow(_stations[index], audioService);
                  },
                  childCount: _stations.length,
                ),
              ),
            ],
            if (mergedArtistsOnline.isEmpty &&
                _localArtists.isEmpty &&
                mergedSongsOnline.isEmpty &&
                _localSongs.isEmpty &&
                _stations.isEmpty)
              _buildTabEmptySliver(),
          ],
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
        ],
      ),
    );
  }

  Widget _buildArtistsTab(AudioPlayerService audioService, double bottomPad) {
    final mergedArtistsOnline = _mergedOnlineArtists();
    final accentColor = Theme.of(context).colorScheme.primary;

    return NotificationListener<ScrollStartNotification>(
      onNotification: (_) {
        if (_searchFocus.hasFocus) _searchFocus.unfocus();
        return false;
      },
      child: CustomScrollView(
        slivers: [
          if (_query.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: accentColor.withOpacity(0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.person_rounded,
                          size: 34, color: accentColor),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Search for artists',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Search by artist name',
                      style: TextStyle(color: Colors.grey[600], fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          if (_loading) _buildLoadingSliver(),
          if (_query.isNotEmpty && !_loading) ...[
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
            if (_localArtists.isNotEmpty || mergedArtistsOnline.isNotEmpty)
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, i) {
                    if (i < _localArtists.length) {
                      return _buildLocalArtistRow(
                          _localArtists[i], audioService);
                    }
                    final onlineIndex = i - _localArtists.length;
                    if (onlineIndex >= 0 && onlineIndex < mergedArtistsOnline.length) {
                      return _buildArtistRow(
                          mergedArtistsOnline[onlineIndex], audioService);
                    }
                    return const SizedBox.shrink();
                  },
                  childCount: _localArtists.length + mergedArtistsOnline.length,
                ),
              ),
            if (_localArtists.isNotEmpty && mergedArtistsOnline.isNotEmpty)
              const SliverToBoxAdapter(child: SizedBox(height: 8)),
            if (_localArtists.isEmpty && mergedArtistsOnline.isEmpty)
              _buildTabEmptySliver(),
          ],
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
        ],
      ),
    );
  }

  Widget _buildSongsTab(AudioPlayerService audioService, double bottomPad) {
    final mergedSongsOnline = _mergedOnlineTracks();
    final accentColor = Theme.of(context).colorScheme.primary;

    return NotificationListener<ScrollStartNotification>(
      onNotification: (_) {
        if (_searchFocus.hasFocus) _searchFocus.unfocus();
        return false;
      },
      child: CustomScrollView(
        slivers: [
          if (_query.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: accentColor.withOpacity(0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.music_note_rounded,
                          size: 34, color: accentColor),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Search for songs',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Search by song or artist',
                      style: TextStyle(color: Colors.grey[600], fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          if (_loading) _buildLoadingSliver(),
          if (_query.isNotEmpty && !_loading) ...[
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
            if (_localSongs.isNotEmpty || mergedSongsOnline.isNotEmpty)
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, i) {
                    if (i < _localSongs.length) {
                      return _buildLocalSongRow(_localSongs[i], audioService);
                    }
                    final onlineIndex = i - _localSongs.length;
                    if (onlineIndex >= 0 && onlineIndex < mergedSongsOnline.length) {
                      return _buildSongRow(
                          mergedSongsOnline[onlineIndex], audioService);
                    }
                    return const SizedBox.shrink();
                  },
                  childCount: _localSongs.length + mergedSongsOnline.length,
                ),
              ),
            if (_localSongs.isNotEmpty && mergedSongsOnline.isNotEmpty)
              const SliverToBoxAdapter(child: SizedBox(height: 8)),
            if (_localSongs.isEmpty && mergedSongsOnline.isEmpty)
              _buildTabEmptySliver(),
          ],
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
        ],
      ),
    );
  }

  Widget _buildRadioTab(AudioPlayerService audioService, double bottomPad) {
    final accentColor = Theme.of(context).colorScheme.primary;

    return NotificationListener<ScrollStartNotification>(
      onNotification: (_) {
        if (_searchFocus.hasFocus) _searchFocus.unfocus();
        return false;
      },
      child: CustomScrollView(
        slivers: [
          if (_query.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: accentColor.withOpacity(0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.radio_rounded,
                          size: 34, color: accentColor),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Search for radio stations',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Discover live radio worldwide',
                      style: TextStyle(color: Colors.grey[600], fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          if (_loading) _buildLoadingSliver(),
          if (_query.isNotEmpty && !_loading) ...[
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
            if (_stations.isNotEmpty)
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (_, i) => _buildStationRow(_stations[i], audioService),
                  childCount: _stations.length,
                ),
              ),
            if (_stations.isEmpty) _buildTabEmptySliver(),
          ],
          SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
        ],
      ),
    );
  }

  SliverToBoxAdapter _buildLoadingSliver() {
    return const SliverToBoxAdapter(child: _SkeletonLoader());
  }

  SliverToBoxAdapter _buildTabEmptySliver() {
    return SliverToBoxAdapter(
      child: SizedBox(
        height: 280,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: Colors.grey[900],
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.search_off_rounded,
                  size: 34, color: Colors.grey[600]),
            ),
            const SizedBox(height: 20),
            Text(
              'No results for',
              style: TextStyle(color: Colors.grey[500], fontSize: 14),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 48),
              child: Text(
                '"$_query"',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Try a different spelling or keyword',
              style: TextStyle(color: Colors.grey[600], fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildArtistRow(ITunesArtist artist, AudioPlayerService audioService) {
    final hash = artist.artistName.codeUnits.fold(0, (a, b) => a + b);
    final hue = (hash % 360).toDouble();
    final avatarColor = HSLColor.fromAHSL(1, hue, 0.55, 0.38).toColor();
    final initial =
        artist.artistName.isNotEmpty ? artist.artistName[0].toUpperCase() : '?';
    final cachedArtistImagePath = _cachedArtistImagePath(artist.artistName);
    final onlinePortraitUrl = cachedArtistImagePath == null
        ? _onlineArtistPortraitUrls[artist.artistName.toLowerCase()]
        : null;
    if (cachedArtistImagePath == null &&
        !_onlineArtistPortraitUrls
            .containsKey(artist.artistName.toLowerCase())) {
      _ensureOnlineArtistPortrait(artist);
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _navigateToArtist(artist, audioService),
        splashColor: _splashColor,
        highlightColor: _highlightColor,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 56,
                height: 56,
                child: ClipOval(
                  child: cachedArtistImagePath != null
                      ? Image.file(
                          File(cachedArtistImagePath),
                          cacheWidth: 168,
                          cacheHeight: 168,
                          filterQuality: FilterQuality.low,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              _initialsAvatar(initial, avatarColor),
                        )
                      : (onlinePortraitUrl != null &&
                              onlinePortraitUrl.isNotEmpty)
                          ? CachedNetworkImage(
                              imageUrl: onlinePortraitUrl,
                              memCacheWidth: 168,
                              memCacheHeight: 168,
                              fit: BoxFit.cover,
                              placeholder: (_, __) =>
                                  _initialsAvatar(initial, avatarColor),
                              errorWidget: (_, __, ___) =>
                                  _initialsAvatar(initial, avatarColor),
                            )
                          : _initialsAvatar(initial, avatarColor),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      artist.artistName,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface,
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (artist.primaryGenre.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        artist.primaryGenre,
                        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalArtistRow(
    _LocalArtistResult artist,
    AudioPlayerService audioService,
  ) {
    final hash = artist.artistName.codeUnits.fold(0, (a, b) => a + b);
    final hue = (hash % 360).toDouble();
    final avatarColor = HSLColor.fromAHSL(1, hue, 0.55, 0.38).toColor();
    final initial =
        artist.artistName.isNotEmpty ? artist.artistName[0].toUpperCase() : '?';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          final cachedArtistImagePath =
              _cachedArtistImagePath(artist.artistName);
          _saveRecentSearch(
            title: artist.artistName,
            subtitle: 'Artist',
            artwork: cachedArtistImagePath,
            type: 'artist',
          );
          pushMaterialPage(
            context,
            ArtistPage(
              artistName: artist.artistName,
              songs: artist.files,
              artistArtwork: cachedArtistImagePath,
            ),
          );
        },
        splashColor: _splashColor,
        highlightColor: _highlightColor,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 56,
                height: 56,
                child: ClipOval(
                  child: _cachedArtistImagePath(artist.artistName) != null
                      ? Image.file(
                          File(_cachedArtistImagePath(artist.artistName)!),
                          cacheWidth: 168,
                          cacheHeight: 168,
                          filterQuality: FilterQuality.low,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              _initialsAvatar(initial, avatarColor),
                        )
                      : _initialsAvatar(initial, avatarColor),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            artist.artistName,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.onSurface,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            borderRadius: BorderRadius.circular(3),
                            border:
                                Border.all(color: Colors.white24, width: 0.5),
                          ),
                          child: const Text(
                            'OFFLINE',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${artist.files.length} track${artist.files.length == 1 ? '' : 's'} in library',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalSongRow(
    _LocalSongResult result,
    AudioPlayerService audioService,
  ) {
    final song = result.song;
    final libraryFiles = _libraryFiles(audioService);

    final currentMedia = audioService.player.sequenceState?.currentSource?.tag as MediaItem?;
    final isPlaying = currentMedia?.id == result.file.path;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          _saveRecentSearch(
            title: song.title,
            subtitle: song.artist,
            artwork: song.albumArt,
            type: 'song',
          );
          audioService.playFileInContext(result.file, libraryFiles);
        },
        onLongPress: () {
          final settings = Provider.of<SettingsModel>(context, listen: false);
          if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
            HapticFeedback.mediumImpact();
          }
          _showLocalSongOptions(result, audioService, libraryFiles);
        },
        splashColor: _splashColor,
        highlightColor: _highlightColor,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, top: 9, bottom: 9),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 50,
                  height: 50,
                  child: _localArtworkOrFallback(
                    artworkPath: song.albumArt,
                    fallback: _artPlaceholder(isRadio: false),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            song.title,
                            style: TextStyle(
                              color: isPlaying 
                                  ? Theme.of(context).colorScheme.primary 
                                  : Colors.white,
                              fontWeight: isPlaying ? FontWeight.bold : FontWeight.w600,
                              fontSize: 14,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            borderRadius: BorderRadius.circular(3),
                            border:
                                Border.all(color: Colors.white24, width: 0.5),
                          ),
                          child: const Text(
                            'OFFLINE',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      song.album.isNotEmpty
                          ? '${song.artist} · ${song.album}'
                          : song.artist,
                      style: TextStyle(color: Colors.grey[500], fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () =>
                    _showLocalSongOptions(result, audioService, libraryFiles),
                icon: Icon(Icons.more_vert, color: Colors.grey[400], size: 22),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showLocalSongOptions(
    _LocalSongResult result,
    AudioPlayerService audioService,
    List<File> libraryFiles,
  ) {
    final song = result.song;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (ctx) => SongMenuSheet(
        song: song,
        accentColor: Colors.deepPurple.shade400,
        options: [
          SongMenuOption(
            icon: Icons.play_arrow_rounded,
            title: 'Play from library',
            color: Colors.deepPurple.shade300,
            onTap: () {
              _saveRecentSearch(
                title: song.title,
                subtitle: song.artist,
                artwork: song.albumArt,
                type: 'song',
              );
              audioService.playFileInContext(result.file, libraryFiles);
            },
          ),
          SongMenuOption(
            icon: Icons.person_outline_rounded,
            title: 'Go to artist',
            color: Colors.tealAccent.shade400,
            onTap: () {
              final artistName = _primaryArtistName(song.artist);
              _saveRecentSearch(
                title: artistName,
                subtitle: 'Artist',
                artwork: song.albumArt.isNotEmpty ? song.albumArt : null,
                type: 'artist',
              );
              pushMaterialPage(
                context,
                ArtistPage(
                  artistName: artistName,
                  songs: libraryFiles.where((f) {
                    final s = _metadataCache.createSongFromFile(f);
                    return _splitArtistNames(s.artist)
                        .any((name) => _fuzzyMatch(artistName, name));
                  }).toList(),
                  artistArtwork:
                      song.albumArt.isNotEmpty ? song.albumArt : null,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _localArtworkOrFallback({
    required String artworkPath,
    required Widget fallback,
  }) {
    if (artworkPath.isEmpty) return fallback;
    return Image.file(
      File(artworkPath),
      cacheWidth: 168,
      cacheHeight: 168,
      filterQuality: FilterQuality.low,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => fallback,
    );
  }

  // ── Search bar ────────────────────────────────────────────────────────────

  Widget _buildSearchBar() {
    final focused = _searchFocus.hasFocus;
    final accentColor = Theme.of(context).colorScheme.primary;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      height: 56,
      decoration: BoxDecoration(
        color: const Color(0xFF1C1C1E),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: focused ? accentColor : _searchBorderIdle,
          width: 1.5,
        ),
      ),
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(
            Icons.search_rounded,
            color: focused ? accentColor : Colors.grey[500],
            size: 22,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocus,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w400,
                letterSpacing: 0.1,
              ),
              decoration: InputDecoration(
                hintText: 'Artists, songs, radio...',
                hintStyle: TextStyle(
                  color: Colors.grey[600],
                  fontSize: 16,
                  fontWeight: FontWeight.w400,
                ),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              onSubmitted: (v) {
                _searchFocus.unfocus();
                if (v.trim().isNotEmpty) {
                  _debounceTimer?.cancel();
                  _runSearch(v);
                }
              },
            ),
          ),
          if (_query.isNotEmpty) ...[
            const SizedBox(width: 4),
            GestureDetector(
              onTap: () {
                _searchController.clear();
                _onSearchChanged('');
              },
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: Colors.grey[700],
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.close_rounded,
                  color: Colors.white,
                  size: 13,
                ),
              ),
            ),
            const SizedBox(width: 12),
          ] else
            const SizedBox(width: 12),
        ],
      ),
    );
  }

  // ── Section header ────────────────────────────────────────────────────────

  SliverToBoxAdapter _sectionHeader(String label) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
        child: Text(
          label,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 18,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
      ),
    );
  }

  Widget _initialsAvatar(String initial, Color color) {
    return Container(
      color: color,
      alignment: Alignment.center,
      child: Text(
        initial,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          fontSize: 22,
        ),
      ),
    );
  }

  // ── Song row ──────────────────────────────────────────────────────────────

  Widget _buildSongRow(ITunesTrack track, AudioPlayerService audioService) {
    final hasArt = track.artworkUrl.isNotEmpty;
    final currentMedia = audioService.player.sequenceState?.currentSource?.tag as MediaItem?;
    final isPlaying = currentMedia != null && 
        currentMedia.title.toLowerCase() == track.trackName.toLowerCase() &&
        currentMedia.artist?.toLowerCase() == track.artistName.toLowerCase();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          _saveRecentSearch(
            title: track.trackName,
            subtitle: track.artistName,
            artwork: track.artworkUrl,
            type: 'song',
          );
          _playLocalMatch(track, audioService);
        },
        onLongPress: () {
          final settings = Provider.of<SettingsModel>(context, listen: false);
          if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
            HapticFeedback.mediumImpact();
          }
          _showSongOptions(track, audioService);
        },
        splashColor: _splashColor,
        highlightColor: _highlightColor,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, top: 9, bottom: 9),
          child: Row(
            children: [
              // Artwork
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 50,
                  height: 50,
                  child: hasArt
                      ? CachedNetworkImage(
                          imageUrl: track.artworkUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 100,
                          memCacheHeight: 100,
                          placeholder: (_, __) =>
                              _artPlaceholder(isRadio: false),
                          errorWidget: (_, __, ___) =>
                              _artPlaceholder(isRadio: false),
                        )
                      : _artPlaceholder(isRadio: false),
                ),
              ),
              const SizedBox(width: 14),
              // Title + subtitle
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      track.trackName,
                      style: TextStyle(
                        color: isPlaying
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurface,
                        fontWeight: isPlaying ? FontWeight.bold : FontWeight.w600,
                        fontSize: 14,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      track.collectionName.isNotEmpty
                          ? '${track.artistName} · ${track.collectionName}'
                          : track.artistName,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              // More options
              IconButton(
                onPressed: () => _showSongOptions(track, audioService),
                icon: Icon(Icons.more_vert, color: Colors.grey[400], size: 22),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSongOptions(ITunesTrack track, AudioPlayerService audioService) {
    final menuSong = Song(
      id: '${track.artistName}_${track.trackName}',
      filePath: '',
      title: track.trackName,
      artist: track.artistName,
      album: track.collectionName,
      albumArt: track.artworkUrl,
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (ctx) => SongMenuSheet(
        song: menuSong,
        accentColor: Theme.of(context).colorScheme.primary,
        options: [
          SongMenuOption(
            icon: Icons.play_arrow_rounded,
            title: 'Play from library',
            color: Theme.of(context).colorScheme.primary,
            onTap: () {
              _saveRecentSearch(
                title: track.trackName,
                subtitle: track.artistName,
                artwork: track.artworkUrl,
                type: 'song',
              );
              _playLocalMatch(track, audioService);
            },
          ),
          SongMenuOption(
            icon: Icons.person_outline_rounded,
            title: 'Go to artist',
            color: Colors.tealAccent.shade400,
            onTap: () {
              _navigateToArtist(
                ITunesArtist(
                  artistName: track.artistName,
                  primaryGenre: '',
                  artistLinkUrl: '',
                  artistId: 0,
                ),
                audioService,
              );
            },
          ),
        ],
      ),
    );
  }

  // ── Station row ───────────────────────────────────────────────────────────

  Widget _buildStationRow(
      RadioStation station, AudioPlayerService audioService) {
    final isPlaying = audioService.currentRadioStation?.id == station.id;
    final hasArt = isValidArtwork(station.artworkUrl);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () async {
          final blockReason = await RadioPlaybackGuard.blockingMessage();
          if (blockReason != null) {
            _showSnackBar(blockReason);
            return;
          }
          _saveRecentSearch(
            title: station.name,
            subtitle: 'Radio Station',
            artwork: station.artworkUrl,
            type: 'radio',
          );
          audioService.playRadioStation(station);
        },
        splashColor: _splashColor,
        highlightColor: _highlightColor,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: hasArt
                      ? CachedNetworkImage(
                          imageUrl: station.artworkUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 104,
                          memCacheHeight: 104,
                          placeholder: (_, __) =>
                              _artPlaceholder(isRadio: true),
                          errorWidget: (_, __, ___) =>
                              _artPlaceholder(isRadio: true),
                        )
                      : _artPlaceholder(isRadio: true),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      station.name,
                      style: TextStyle(
                        color: isPlaying
                            ? Theme.of(context).colorScheme.primary
                            : Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (station.genre.isNotEmpty || station.country.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          [
                            if (station.genre.isNotEmpty) station.genre,
                            if (station.country.isNotEmpty) station.country,
                          ].join(' · '),
                          style: TextStyle(
                              color: Colors.grey[600], fontSize: 12.5),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
              // More options
              IconButton(
                onPressed: () => _showRadioOptions(context, station, audioService),
                icon: Icon(Icons.more_vert, color: Colors.grey[400], size: 22),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showRadioOptions(BuildContext context, RadioStation station, AudioPlayerService audioService) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (ctx) => RadioMenuSheet(
        radio: station,
        accentColor: Theme.of(context).colorScheme.primary,
        audioService: audioService,
      ),
    );
  }

  Widget _artPlaceholder({required bool isRadio}) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      color: isRadio ? cs.primaryContainer : cs.surfaceContainerHigh,
      child: Icon(
        isRadio ? Icons.radio_rounded : Icons.music_note_rounded,
        color: isRadio ? cs.onPrimaryContainer : cs.onSurfaceVariant,
        size: isRadio ? 24 : 20,
      ),
    );
  }

  // ── Category card ─────────────────────────────────────────────────────────

  static const _categories = [
    (
      icon: Icons.music_note_rounded,
      label: 'Jazz',
      colors: [Color(0xFF2D1B69), Color(0xFF6D28D9)]
    ),
    (
      icon: Icons.headset_rounded,
      label: 'Dance',
      colors: [Color(0xFF1E3A5F), Color(0xFF1D4ED8)]
    ),
    (
      icon: Icons.mic_rounded,
      label: 'Hip-Hop',
      colors: [Color(0xFF4A044E), Color(0xFFBE185D)]
    ),
    (
      icon: Icons.bolt_rounded,
      label: 'Rock',
      colors: [Color(0xFF7C2D12), Color(0xFFEA580C)]
    ),
    (
      icon: Icons.spa_rounded,
      label: 'Chill',
      colors: [Color(0xFF064E3B), Color(0xFF059669)]
    ),
    (
      icon: Icons.star_rounded,
      label: 'Pop',
      colors: [Color(0xFF3B1278), Color(0xFF9333EA)]
    ),
    (
      icon: Icons.public_rounded,
      label: 'World',
      colors: [Color(0xFF14532D), Color(0xFF16A34A)]
    ),
    (
      icon: Icons.nights_stay_rounded,
      label: 'Ambient',
      colors: [Color(0xFF1C1917), Color(0xFF57534E)]
    ),
  ];

  Widget _buildCategoryCard(int index) {
    final cat = _categories[index];
    final scheme = Theme.of(context).colorScheme;
    
    // Choose dynamic container fills and matching text colors from the theme
    final containerColor = index % 3 == 0 
        ? scheme.primaryContainer 
        : index % 3 == 1 
            ? scheme.secondaryContainer 
            : scheme.tertiaryContainer;
            
    final onContainerColor = index % 3 == 0 
        ? scheme.onPrimaryContainer 
        : index % 3 == 1 
            ? scheme.onSecondaryContainer 
            : scheme.onTertiaryContainer;

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: containerColor,
          boxShadow: [
            BoxShadow(
              color: scheme.shadow.withOpacity(0.08),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: InkWell(
          onTap: () => _searchCategory(cat.label),
          splashColor: onContainerColor.withOpacity(0.12),
          highlightColor: onContainerColor.withOpacity(0.06),
          child: Stack(
            children: [
              // Large stylized watermark icon rotated at bottom-right
              Positioned(
                bottom: -16,
                right: -16,
                child: Transform.rotate(
                  angle: 0.25, // Subtle rotate for premium look
                  child: Icon(
                    cat.icon,
                    size: 80,
                    color: onContainerColor.withOpacity(0.12),
                  ),
                ),
              ),
              // Genre label
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                child: Text(
                  cat.label,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: onContainerColor,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SkeletonLoader extends StatefulWidget {
  const _SkeletonLoader();
  @override
  State<_SkeletonLoader> createState() => _SkeletonLoaderState();
}

class _SkeletonLoaderState extends State<_SkeletonLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
    _anim = CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Widget _box({double? width, required double height, double radius = 5}) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (_, __) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Color.lerp(
            const Color(0xFF1E1E1E),
            const Color(0xFF2E2E2E),
            _anim.value,
          )!,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        children: List.generate(
            6,
            (_) => Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      _box(width: 52, height: 52, radius: 8),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Expanded(child: _box(height: 14, radius: 4)),
                            ]),
                            const SizedBox(height: 7),
                            _box(width: 130, height: 11, radius: 4),
                          ],
                        ),
                      ),
                    ],
                  ),
                )),
      ),
    );
  }
}
