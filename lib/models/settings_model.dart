import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/song_metadata_cache.dart';
import '../services/webdav_service.dart';
import '../services/jellyfin_service.dart';
import '../services/debug_tracer.dart';

class SettingsModel extends ChangeNotifier {
  /// Clear all app caches: station, genre, and song metadata
  Future<int> clearAppCache() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();
    const stationPrefixes = [
      'stations_top_',
      'stations_all_',
      'stations_genre_',
    ];
    int removed = 0;
    // Remove station and genre caches
    for (final key in keys) {
      final isStationCache =
          stationPrefixes.any((prefix) => key.startsWith(prefix));
      if (isStationCache || key == 'genres_all') {
        final didRemove = await prefs.remove(key);
        if (didRemove) removed++;
      }
    }
    // Clear song metadata cache
    await SongMetadataCache().clearCache();
    // Clear recently played cache key
    await prefs.remove('recently_played_items');
    return removed;
  }

  static const String _kGaplessPlaybackKey = 'gapless_playback';
  static const String _kNormalizeVolumeKey = 'normalize_volume';
  static const String _kTrimSilenceKey = 'trim_silence';
  static const String _kAccentColorKey = 'theme_accent_color';
  static const String _kHapticsEnabledKey = 'haptics_enabled';
  static const String _kHapticsOnButtonTapsKey = 'haptics_on_button_taps';
  static const String _kHapticsOnLikesKey = 'haptics_on_likes';
  static const String _kHapticsOnLongPressKey = 'haptics_on_long_press';
  static const String _kHapticsOnSliderScrubbingKey = 'haptics_on_slider_scrubbing';
  static const String _kCookiePlayPauseEnabledKey = 'cookie_play_pause_enabled';
  static const String _kHideNavBarPillWhenActiveKey = 'hide_nav_bar_pill_when_active';
  static const String _kNavBarSwipeEnabledKey = 'nav_bar_swipe_enabled';
  static const String _kDynamicThemeFromSongKey = 'dynamic_theme_from_song';
  static const String _kSourcePathsKey = 'source_paths';
  static const String _kWebdavServersKey = 'webdav_servers';
  static const String _kJellyfinServersKey = 'jellyfin_servers';
  static const String _kPinnedFoldersKey = 'pinned_network_folders';
  static const String _kFollowedArtistsKey = 'followed_artists';
  static const String _kBuiltInPlaylistArtworkKey = 'built_in_playlist_artwork';
  static const String _kDebugTracerEnabledKey = 'debug_tracer_enabled';

  static const List<String> defaultSourcePaths = [
    '/storage/emulated/0/Music',
    '/storage/emulated/0/Download',
  ];

  static const List<Color> accentPresets = [
    Color(0xFF7C5CBF), // Muted Violet
    Color(0xFF2E8B6A), // Muted Emerald
    Color(0xFF5558B8), // Muted Indigo
    Color(0xFFC43B59), // Muted Rose
    Color(0xFFD4880F), // Muted Amber
    Color(0xFFC06448), // Terracotta
  ];

  bool _gaplessPlayback = true;
  bool _normalizeVolume = false;
  bool _trimSilence = false;
  Color _accentColor = const Color(0xFF7C5CBF);
  bool _hapticsEnabled = true;
  bool _hapticsOnButtonTaps = true;
  bool _hapticsOnLikes = true;
  bool _hapticsOnLongPress = true;
  bool _hapticsOnSliderScrubbing = true;
  bool _cookiePlayPauseEnabled = true;
  bool _hideNavBarPillWhenActive = false;
  bool _navBarSwipeEnabled = false;
  bool _dynamicThemeFromSong = false;
  List<String> _sourcePaths = List.from(defaultSourcePaths);
  List<WebdavServerConfig> _webdavServers = [];
  List<JellyfinServerConfig> _jellyfinServers = [];
  List<PinnedNetworkFolder> _pinnedFolders = [];
  List<String> _followedArtists = [];
  Map<String, String> _builtInPlaylistArtwork = {};
  bool _debugTracerEnabled = false;

  SettingsModel() {
    _loadSettings();
  }

  bool get gaplessPlayback => _gaplessPlayback;
  bool get normalizeVolume => _normalizeVolume;
  bool get trimSilence => _trimSilence;
  Color get accentColor => _accentColor;
  bool get hapticsEnabled => _hapticsEnabled;
  bool get hapticsOnButtonTaps => _hapticsOnButtonTaps;
  bool get hapticsOnLikes => _hapticsOnLikes;
  bool get hapticsOnLongPress => _hapticsOnLongPress;
  bool get hapticsOnSliderScrubbing => _hapticsOnSliderScrubbing;
  bool get cookiePlayPauseEnabled => _cookiePlayPauseEnabled;
  bool get hideNavBarPillWhenActive => _hideNavBarPillWhenActive;
  bool get navBarSwipeEnabled => _navBarSwipeEnabled;
  bool get dynamicThemeFromSong => _dynamicThemeFromSong;
  List<String> get sourcePaths => List.unmodifiable(_sourcePaths);
  List<WebdavServerConfig> get webdavServers => List.unmodifiable(_webdavServers);
  List<JellyfinServerConfig> get jellyfinServers => List.unmodifiable(_jellyfinServers);
  List<PinnedNetworkFolder> get pinnedFolders => List.unmodifiable(_pinnedFolders);
  List<String> get followedArtists => List.unmodifiable(_followedArtists);
  bool isArtistFollowed(String artistName) {
    final target = artistName.trim().toLowerCase();
    if (target.isEmpty) return false;
    return _followedArtists.any((a) => a.toLowerCase() == target);
  }
  String? getBuiltInPlaylistArtwork(String playlistId) {
    final p = _builtInPlaylistArtwork[playlistId];
    return (p != null && p.isNotEmpty) ? p : null;
  }
  bool get debugTracerEnabled => _debugTracerEnabled;

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    _gaplessPlayback = prefs.getBool(_kGaplessPlaybackKey) ?? true;
    _normalizeVolume = prefs.getBool(_kNormalizeVolumeKey) ?? false;
    _trimSilence = prefs.getBool(_kTrimSilenceKey) ?? false;
    _hapticsEnabled = prefs.getBool(_kHapticsEnabledKey) ?? true;
    _hapticsOnButtonTaps = prefs.getBool(_kHapticsOnButtonTapsKey) ?? true;
    _hapticsOnLikes = prefs.getBool(_kHapticsOnLikesKey) ?? true;
    _hapticsOnLongPress = prefs.getBool(_kHapticsOnLongPressKey) ?? true;
    _hapticsOnSliderScrubbing = prefs.getBool(_kHapticsOnSliderScrubbingKey) ?? true;
    _cookiePlayPauseEnabled = prefs.getBool(_kCookiePlayPauseEnabledKey) ?? true;
    _hideNavBarPillWhenActive = prefs.getBool(_kHideNavBarPillWhenActiveKey) ?? false;
    _navBarSwipeEnabled = prefs.getBool(_kNavBarSwipeEnabledKey) ?? false;
    _dynamicThemeFromSong = prefs.getBool(_kDynamicThemeFromSongKey) ?? false;
    _debugTracerEnabled = prefs.getBool(_kDebugTracerEnabledKey) ?? false;
    DebugTracer.instance.setEnabled(_debugTracerEnabled);
    final accentVal = prefs.getInt(_kAccentColorKey);
    if (accentVal != null) {
      _accentColor = Color(accentVal);
    } else {
      _accentColor = const Color(0xFF7C5CBF);
    }
    final savedPaths = prefs.getStringList(_kSourcePathsKey);
    if (savedPaths != null && savedPaths.isNotEmpty) {
      _sourcePaths = savedPaths;
    }
    final savedWebdav = prefs.getStringList(_kWebdavServersKey);
    if (savedWebdav != null) {
      try {
        _webdavServers = savedWebdav
            .map((s) => WebdavServerConfig.fromJson(jsonDecode(s) as Map<String, dynamic>))
            .toList();
      } catch (e) {
        debugPrint('Error decoding webdav servers: $e');
      }
    }
    final savedJellyfin = prefs.getStringList(_kJellyfinServersKey);
    if (savedJellyfin != null) {
      try {
        _jellyfinServers = savedJellyfin
            .map((s) => JellyfinServerConfig.fromJson(jsonDecode(s) as Map<String, dynamic>))
            .toList();
      } catch (e) {
        debugPrint('Error decoding jellyfin servers: $e');
      }
    }
    final savedPinned = prefs.getStringList(_kPinnedFoldersKey);
    if (savedPinned != null) {
      try {
        _pinnedFolders = savedPinned
            .map((s) => PinnedNetworkFolder.fromJson(jsonDecode(s) as Map<String, dynamic>))
            .toList();
      } catch (e) {
        debugPrint('Error decoding pinned folders: $e');
      }
    }
    final savedFollowed = prefs.getStringList(_kFollowedArtistsKey);
    if (savedFollowed != null) {
      _followedArtists = savedFollowed
          .map((a) => a.trim())
          .where((a) => a.isNotEmpty)
          .toList();
    }
    final savedBuiltInArt = prefs.getString(_kBuiltInPlaylistArtworkKey);
    if (savedBuiltInArt != null && savedBuiltInArt.isNotEmpty) {
      try {
        final decoded = jsonDecode(savedBuiltInArt) as Map<String, dynamic>;
        _builtInPlaylistArtwork = {
          for (final entry in decoded.entries)
            if (entry.value is String && (entry.value as String).isNotEmpty)
              entry.key: entry.value as String,
        };
      } catch (e) {
        debugPrint('Error decoding built-in playlist artwork: $e');
      }
    }
    notifyListeners();
  }

  Future<void> _saveBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }


  void setGaplessPlayback(bool value) {
    _gaplessPlayback = value;
    _saveBool(_kGaplessPlaybackKey, value);
    notifyListeners();
  }

  void setNormalizeVolume(bool value) {
    _normalizeVolume = value;
    _saveBool(_kNormalizeVolumeKey, value);
    notifyListeners();
  }

  void setTrimSilence(bool value) {
    _trimSilence = value;
    _saveBool(_kTrimSilenceKey, value);
    notifyListeners();
  }

  void setHapticsEnabled(bool value) {
    _hapticsEnabled = value;
    _saveBool(_kHapticsEnabledKey, value);
    notifyListeners();
  }

  void setHapticsOnButtonTaps(bool value) {
    _hapticsOnButtonTaps = value;
    _saveBool(_kHapticsOnButtonTapsKey, value);
    notifyListeners();
  }

  void setHapticsOnLikes(bool value) {
    _hapticsOnLikes = value;
    _saveBool(_kHapticsOnLikesKey, value);
    notifyListeners();
  }

  void setHapticsOnLongPress(bool value) {
    _hapticsOnLongPress = value;
    _saveBool(_kHapticsOnLongPressKey, value);
    notifyListeners();
  }

  void setHapticsOnSliderScrubbing(bool value) {
    _hapticsOnSliderScrubbing = value;
    _saveBool(_kHapticsOnSliderScrubbingKey, value);
    notifyListeners();
  }

  void setCookiePlayPauseEnabled(bool value) {
    _cookiePlayPauseEnabled = value;
    _saveBool(_kCookiePlayPauseEnabledKey, value);
    notifyListeners();
  }

  void setHideNavBarPillWhenActive(bool value) {
    _hideNavBarPillWhenActive = value;
    _saveBool(_kHideNavBarPillWhenActiveKey, value);
    notifyListeners();
  }

  void setNavBarSwipeEnabled(bool value) {
    _navBarSwipeEnabled = value;
    _saveBool(_kNavBarSwipeEnabledKey, value);
    notifyListeners();
  }

  void setDynamicThemeFromSong(bool value) {
    _dynamicThemeFromSong = value;
    _saveBool(_kDynamicThemeFromSongKey, value);
    notifyListeners();
  }

  void setDebugTracerEnabled(bool value) {
    _debugTracerEnabled = value;
    _saveBool(_kDebugTracerEnabledKey, value);
    DebugTracer.instance.setEnabled(value);
    notifyListeners();
  }

  Future<void> addSourcePath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty || _sourcePaths.contains(trimmed)) return;
    _sourcePaths = [..._sourcePaths, trimmed];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kSourcePathsKey, _sourcePaths);
    notifyListeners();
  }

  Future<void> removeSourcePath(String path) async {
    _sourcePaths = _sourcePaths.where((p) => p != path).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kSourcePathsKey, _sourcePaths);
    notifyListeners();
  }

  Future<void> resetSourcePaths() async {
    _sourcePaths = List.from(defaultSourcePaths);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kSourcePathsKey, _sourcePaths);
    notifyListeners();
  }

  Future<void> addWebdavServer(WebdavServerConfig server) async {
    if (_webdavServers.any((s) => s.url == server.url)) return;
    _webdavServers = [..._webdavServers, server];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kWebdavServersKey,
      _webdavServers.map((s) => jsonEncode(s.toJson())).toList(),
    );
    notifyListeners();
  }

  Future<void> removeWebdavServer(String id) async {
    _webdavServers = _webdavServers.where((s) => s.id != id).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kWebdavServersKey,
      _webdavServers.map((s) => jsonEncode(s.toJson())).toList(),
    );
    notifyListeners();
  }

  Future<void> addJellyfinServer(JellyfinServerConfig server) async {
    if (_jellyfinServers.any((s) => s.url == server.url)) return;
    _jellyfinServers = [..._jellyfinServers, server];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kJellyfinServersKey,
      _jellyfinServers.map((s) => jsonEncode(s.toJson())).toList(),
    );
    notifyListeners();
  }

  Future<void> removeJellyfinServer(String id) async {
    _jellyfinServers = _jellyfinServers.where((s) => s.id != id).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kJellyfinServersKey,
      _jellyfinServers.map((s) => jsonEncode(s.toJson())).toList(),
    );
    notifyListeners();
  }

  void setAccentColor(Color color) async {
    _accentColor = color;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kAccentColorKey, color.value);
    notifyListeners();
  }

  Future<int> clearStationCache() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();
    const prefixes = [
      'stations_top_',
      'stations_all_',
      'stations_genre_',
    ];

    var removed = 0;
    for (final key in keys) {
      final isStationCache = prefixes.any((prefix) => key.startsWith(prefix));
      if (isStationCache || key == 'genres_all') {
        final didRemove = await prefs.remove(key);
        if (didRemove) {
          removed++;
        }
      }
    }
    return removed;
  }

  Future<void> pinNetworkFolder(PinnedNetworkFolder folder) async {
    if (_pinnedFolders.any((f) => f.id == folder.id)) return;
    _pinnedFolders = [..._pinnedFolders, folder];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kPinnedFoldersKey,
      _pinnedFolders.map((f) => jsonEncode(f.toJson())).toList(),
    );
    notifyListeners();
  }

  Future<void> unpinNetworkFolder(String id) async {
    _pinnedFolders = _pinnedFolders.where((f) => f.id != id).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kPinnedFoldersKey,
      _pinnedFolders.map((f) => jsonEncode(f.toJson())).toList(),
    );
    notifyListeners();
  }

  Future<void> updatePinnedNetworkFolder(
    String id, {
    String? name,
    String? artworkPath,
    bool clearArtwork = false,
    int? artworkColor,
  }) async {
    _pinnedFolders = _pinnedFolders.map((f) {
      if (f.id == id) {
        return PinnedNetworkFolder(
          id: f.id,
          name: name ?? f.name,
          type: f.type,
          serverId: f.serverId,
          serverName: f.serverName,
          path: f.path,
          controlUrl: f.controlUrl,
          artworkPath: clearArtwork ? null : (artworkPath ?? f.artworkPath),
          artworkColor: artworkColor ?? f.artworkColor,
        );
      }
      return f;
    }).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _kPinnedFoldersKey,
      _pinnedFolders.map((f) => jsonEncode(f.toJson())).toList(),
    );
    notifyListeners();
  }

  Future<void> toggleFollowArtist(String artistName) async {
    final trimmed = artistName.trim();
    if (trimmed.isEmpty) return;
    final lower = trimmed.toLowerCase();
    final existingIndex =
        _followedArtists.indexWhere((a) => a.toLowerCase() == lower);
    if (existingIndex >= 0) {
      _followedArtists = List<String>.from(_followedArtists)
        ..removeAt(existingIndex);
    } else {
      _followedArtists = [..._followedArtists, trimmed];
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kFollowedArtistsKey, _followedArtists);
  }

  Future<void> setBuiltInPlaylistArtwork(String playlistId, String? path) async {
    final next = Map<String, String>.from(_builtInPlaylistArtwork);
    if (path == null || path.isEmpty) {
      next.remove(playlistId);
    } else {
      next[playlistId] = path;
    }
    _builtInPlaylistArtwork = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kBuiltInPlaylistArtworkKey,
      jsonEncode(_builtInPlaylistArtwork),
    );
  }
}

class PinnedNetworkFolder {
  final String id;
  final String name;
  final String type; // 'upnp', 'webdav', or 'jellyfin'
  final String serverId;
  final String serverName;
  final String path;
  final String? controlUrl; // for UPnP
  final String? artworkPath;
  final int? artworkColor;

  PinnedNetworkFolder({
    required this.id,
    required this.name,
    required this.type,
    required this.serverId,
    required this.serverName,
    required this.path,
    this.controlUrl,
    this.artworkPath,
    this.artworkColor,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        'serverId': serverId,
        'serverName': serverName,
        'path': path,
        'controlUrl': controlUrl,
        'artworkPath': artworkPath,
        'artworkColor': artworkColor,
      };

  factory PinnedNetworkFolder.fromJson(Map<String, dynamic> json) => PinnedNetworkFolder(
        id: json['id'] as String,
        name: json['name'] as String,
        type: json['type'] as String,
        serverId: json['serverId'] as String,
        serverName: json['serverName'] as String,
        path: json['path'] as String,
        controlUrl: json['controlUrl'] as String?,
        artworkPath: json['artworkPath'] as String?,
        artworkColor: json['artworkColor'] as int?,
      );
}

