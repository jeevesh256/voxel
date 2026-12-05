import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:audio_session/audio_session.dart';
import 'package:provider/provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'services/audio_service.dart';
import 'models/settings_model.dart';
import 'models/favourite_radios_model.dart';
import 'services/playlist_handler.dart';
import 'pages/home_page.dart';
import 'pages/search_page.dart';
import 'pages/library_page.dart';
import 'pages/settings_page.dart';
import 'pages/playlist_page.dart';
import 'pages/artist_page.dart';
import 'pages/all_stations_page.dart';
import 'pages/profile_page.dart';
import 'pages/wrapped_page.dart';
import 'pages/recents_page.dart';
import 'pages/latest_releases_page.dart';
import 'widgets/persistent_overlay.dart';
import 'widgets/squishy_action_button.dart';
import 'widgets/voxel_toast.dart';
import 'widgets/player_theme_wrapper.dart';
import 'utils/m3e_scroll_behavior.dart';

void main() async {
  // Ensure Flutter bindings are initialized
  WidgetsFlutterBinding.ensureInitialized();

  // Create initializer widget to handle setup
  runApp(const MyInitializer());
}

class MyInitializer extends StatefulWidget {
  const MyInitializer({super.key});

  @override
  State<MyInitializer> createState() => _MyInitializerState();
}

class _MyInitializerState extends State<MyInitializer> {
  String? _error;
  bool _isLoading = true;
  AudioPlayerService? _audioService;
  PlaylistHandler? _playlistHandler;

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    try {
      debugPrint('Starting initialization...');

      // Initialize background playback
      await JustAudioBackground.init(
        androidNotificationChannelId: 'com.example.voxel.channel.audio',
        androidNotificationChannelName: 'Voxel Music Player',
        androidNotificationOngoing: false,
        androidShowNotificationBadge: true,
        notificationColor: const Color(0xFF2196f3),
      );

      if (Platform.isAndroid) {
        await Permission.notification.request();
      }

      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());

      // Initialize services
      final playlistHandler = PlaylistHandler();
      final audioService = AudioPlayerService(playlistHandler);

      if (mounted) {
        setState(() {
          _playlistHandler = playlistHandler;
          _audioService = audioService;
          _isLoading = false;
        });
      }
    } catch (e, stack) {
      debugPrint('Initialization error: $e');
      debugPrint('Stack trace: $stack');
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return MaterialApp(
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text(
                    'Failed to initialize audio services',
                    style: TextStyle(fontSize: 18),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.red),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_isLoading || _audioService == null || _playlistHandler == null) {
      return const MaterialApp(
        home: Scaffold(
          body: Center(
            child: CircularProgressIndicator(),
          ),
        ),
      );
    }

    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _playlistHandler!),
        ChangeNotifierProvider.value(value: _audioService!),
        ChangeNotifierProvider(create: (_) => SettingsModel()),
        ChangeNotifierProvider(create: (_) => FavouriteRadiosModel()),
      ],
      child: const MyApp(),
    );
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsModel>();
    final accentColor = settings.accentColor;

    // Use context.select to only rebuild MaterialApp when the artwork path changes
    // (i.e. when a new song starts). Previously context.watch<AudioPlayerService>()
    // caused the entire MaterialApp to rebuild on every notifyListeners() call.
    final artPath = context.select<AudioPlayerService, String>((svc) {
      final track = svc.currentTrack;
      if (track?.artUri == null) return '';
      return track!.artUri!.scheme == 'file'
          ? track.artUri!.toFilePath()
          : track.artUri!.toString();
    });

    if (settings.dynamicThemeFromSong) {
      return PlayerThemeWrapper(
        artPath: artPath,
        fallbackColor: accentColor,
        builder: (context, dynamicScheme, extractedColor) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            title: 'Voxel Music Player',
            scrollBehavior: const M3EScrollBehavior(),
            theme: _buildThemeData(dynamicScheme, extractedColor),
            home: const MusicApp(),
          );
        },
      );
    }

    final scheme = ColorScheme.fromSeed(
      seedColor: accentColor,
      brightness: Brightness.dark,
    ).copyWith(primary: accentColor);

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Voxel Music Player',
      scrollBehavior: const M3EScrollBehavior(),
      theme: _buildThemeData(scheme, accentColor),
      home: const MusicApp(),
    );
  }

  ThemeData _buildThemeData(ColorScheme scheme, Color primaryColor) {
    return ThemeData(
      colorScheme: scheme,
      primaryColor: primaryColor,
      useMaterial3: true,
      scaffoldBackgroundColor: scheme.surface,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      splashFactory: NoSplash.splashFactory,

      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: IconThemeData(color: scheme.onSurface),
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
      ),

      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        indicatorColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: scheme.primary, size: 24);
          }
          return IconThemeData(color: scheme.onSurfaceVariant.withOpacity(0.7), size: 24);
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final base = TextStyle(fontSize: 11, color: scheme.onSurfaceVariant.withOpacity(0.7));
          if (states.contains(WidgetState.selected)) {
            return base.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            );
          }
          return base;
        }),
        elevation: 0,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      ),

        // ── Bottom Sheet ───────────────────────────────────────
        bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: scheme.surfaceContainerHigh,
          modalBackgroundColor: scheme.surfaceContainerHigh,
          surfaceTintColor: Colors.transparent,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
          showDragHandle: false,
        ),

        // ── Dialog ────────────────────────────────────────────
        dialogTheme: DialogThemeData(
          backgroundColor: scheme.surfaceContainerHigh,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          titleTextStyle: TextStyle(
            color: scheme.onSurface,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
          contentTextStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14),
        ),

        // ── Divider ────────────────────────────────────────────
        dividerTheme: DividerThemeData(
          color: scheme.outlineVariant,
          thickness: 0.7,
          space: 0,
        ),

        // ── Switch ────────────────────────────────────────────
        switchTheme: SwitchThemeData(
          thumbIcon: WidgetStateProperty.fromMap({
            WidgetState.selected: const Icon(Icons.check),
            WidgetState.any: null,
          }),
        ),

        // ── ListTile ──────────────────────────────────────────
        listTileTheme: ListTileThemeData(
          iconColor: scheme.onSurfaceVariant,
          textColor: scheme.onSurface,
          subtitleTextStyle: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
        ),

        // ── TabBar ────────────────────────────────────────────
        tabBarTheme: TabBarThemeData(
          labelColor: scheme.onSurface,
          unselectedLabelColor: scheme.onSurfaceVariant,
          dividerColor: Colors.transparent,
          indicator: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            color: scheme.primaryContainer,
          ),
          indicatorSize: TabBarIndicatorSize.tab,
          labelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          unselectedLabelStyle:
              const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
        ),

        // ── Slider ────────────────────────────────────────────
        sliderTheme: SliderThemeData(
          activeTrackColor: scheme.primary,
          inactiveTrackColor: scheme.surfaceContainerHighest,
          thumbColor: scheme.primary,
          overlayColor: scheme.primary.withOpacity(0.2),
          trackHeight: 3,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
        ),

        // ── Chip ──────────────────────────────────────────────
        chipTheme: ChipThemeData(
          backgroundColor: scheme.surfaceContainerHigh,
          selectedColor: scheme.primaryContainer,
          labelStyle: TextStyle(color: scheme.onSurface, fontSize: 13),
          side: BorderSide.none,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        ),
      );
    }
}

Future<void> logToFile(String message) async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/debug_log.txt');
    final time = DateTime.now().toIso8601String();
    await file.writeAsString('[$time] $message\n', mode: FileMode.append, flush: true);
  } catch (e) {
    // ignore
  }
}

class MusicApp extends StatefulWidget {
  final int initialIndex;

  const MusicApp({
    super.key,
    this.initialIndex = 0,
  });

  @override
  State<MusicApp> createState() => _MusicAppState();
}

class _MusicAppState extends State<MusicApp>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const _backChannel = MethodChannel('com.example.voxel/back_navigation');
  static const SpringDescription _drawerSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 32.0,
  );
  late int _selectedIndex;
  final _searchKey = GlobalKey<SearchPageState>();
  final _libraryKey = GlobalKey<LibraryPageState>();
  final _overlayKey = GlobalKey<PersistentOverlayState>();
  late final List<Widget> _pages;
  late final AnimationController _drawerCtrl = AnimationController(
    vsync: this,
    value: 0.0,
    lowerBound: 0.0,
    upperBound: 1.0,
  );
  String _profileName = 'Voxel';
  String? _profileAvatarPath;
  int _profileIconIndex = 0;
  String _profileVibe = '';
  bool _stackRefreshScheduled = false;
  DateTime? _lastBackTime;
  StreamSubscription<String>? _radioErrorSub;

  late final List<_OverlayNavigatorObserver> _navigatorObservers;

  bool get _isOnSubPage {
    final nav = _navigatorKeys[_selectedIndex].currentState;
    return nav?.canPop() ?? false;
  }

  void _onNavigatorStackChanged() {
    if (!mounted || _stackRefreshScheduled) return;

    void refresh() {
      _stackRefreshScheduled = false;
      if (mounted) {
        setState(() {});
      }
    }

    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      refresh();
      return;
    }

    _stackRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedIndex = widget.initialIndex;
    _navigatorObservers = List.generate(
      _navigatorKeys.length,
      (_) => _OverlayNavigatorObserver(onStackChanged: _onNavigatorStackChanged),
    );
    _pages = [
      HomePage(onOpenProfileDrawer: _openDrawer),
      SearchPage(key: _searchKey),
      LibraryPage(key: _libraryKey),
      SettingsPage(),
    ];
    _loadUserProfile();
    UserProfilePrefs.profileVersion.addListener(_loadUserProfile);
  }

  Future<void> _loadUserProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString(UserProfilePrefs.nameKey) ?? '';
    final avatar = prefs.getString(UserProfilePrefs.avatarPathKey);
    final iconIdx = prefs.getInt(UserProfilePrefs.iconIndexKey) ?? 0;
    final vibe = prefs.getString(UserProfilePrefs.vibeKey) ?? '';
    if (!mounted) return;
    setState(() {
      _profileName = name.isNotEmpty ? name : 'Voxel';
      _profileAvatarPath = avatar;
      _profileIconIndex =
          iconIdx.clamp(0, UserProfilePrefs.avatarIcons.length - 1);
      _profileVibe = vibe;
    });
  }

  void _animateDrawerTo(double target, {double velocity = 0.0}) {
    final sim = SpringSimulation(
      _drawerSpring,
      _drawerCtrl.value,
      target,
      velocity,
    );
    _drawerCtrl.animateWith(sim);
  }

  void _openDrawer() => _animateDrawerTo(1.0);

  void _closeDrawer({double velocity = 0.0}) =>
      _animateDrawerTo(0.0, velocity: velocity);

  void _pushOnHome(Widget page) {
    _drawerCtrl.stop();
    _drawerCtrl.value = 0.0;
    final nav = _navigatorKeys[_selectedIndex].currentState;
    if (nav != null) {
      nav.push(
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => RepaintBoundary(child: page),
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
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Wire up global radio error toast — do once after context is available
    if (_radioErrorSub == null) {
      final audioService = context.read<AudioPlayerService>();
      _radioErrorSub = audioService.radioErrorStream.listen((msg) {
        if (!mounted) return;
        final bottomPad = MediaQuery.of(context).padding.bottom + kBottomNavigationBarHeight + 8.0;
        VoxelToast.show(
          context,
          msg,
          duration: const Duration(milliseconds: 2500),
          icon: Icons.wifi_off_rounded,
        );
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      try {
        final audioService = context.read<AudioPlayerService>();
        audioService.player.stop();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    UserProfilePrefs.profileVersion.removeListener(_loadUserProfile);
    _drawerCtrl.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _radioErrorSub?.cancel();
    super.dispose();
  }

  void _handleBackGestureSync() {
    // 0. Close profile drawer if open
    if (_drawerCtrl.value > 0.05) {
      _closeDrawer();
      return;
    }
    // 1. Close miniplayer if expanded
    if (_overlayKey.currentState?.handleBack() ?? false) return;

    // 2. Check if the root navigator has any active modal sheets or overlays
    final rootNav = Navigator.of(context, rootNavigator: true);
    if (rootNav.canPop()) {
      rootNav.pop();
      return;
    }

    // 3. Pop sub-routes first (e.g. PlaylistPage, ArtistPage, NetworkBrowser subfolders)
    final currentNavigator = _navigatorKeys[_selectedIndex].currentState;
    if (currentNavigator?.canPop() ?? false) {
      currentNavigator?.pop();
      return;
    }

    // 4. Let the current page handle back softly (e.g. SearchPage clearing query)
    if (_selectedIndex == 1 && (_searchKey.currentState?.handleBack() ?? false)) return;
    if (_selectedIndex == 2 && (_libraryKey.currentState?.handleBack() ?? false)) return;

    // 5. Switch to Home tab if not already on Home
    if (_selectedIndex != 0) {
      setState(() => _selectedIndex = 0);
      return;
    }

    // 6. Double back to exit when on Home tab root
    final now = DateTime.now();
    if (_lastBackTime == null || now.difference(_lastBackTime!) > const Duration(seconds: 2)) {
      _lastBackTime = now;
      if (mounted) {
        VoxelToast.show(
          context,
          'Press back again to exit',
          icon: Icons.exit_to_app_rounded,
        );
      }
      return;
    }

    // Exit app on second back press within 2 seconds
    SystemNavigator.pop();
  }

  final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    GlobalKey<NavigatorState>(),
    GlobalKey<NavigatorState>(),
    GlobalKey<NavigatorState>(),
    GlobalKey<NavigatorState>(),
  ];



  @override
  Widget build(BuildContext context) {
    void handleTabTap(int index) {
      if (index == _selectedIndex) {
        final navigator = _navigatorKeys[index].currentState;
        if (navigator != null && navigator.canPop()) {
          navigator.popUntil((route) => route.isFirst);
        }
        return;
      }
      setState(() => _selectedIndex = index);
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _handleBackGestureSync();
      },
      child: Builder(builder: (context) {
        final drawerWidth =
            (MediaQuery.sizeOf(context).width * 0.88).clamp(280.0, 400.0);

        final mainScaffold = Scaffold(
      resizeToAvoidBottomInset: false,
      body: PersistentOverlay(
        key: _overlayKey,
        currentIndex: _selectedIndex,
        onTabChanged: handleTabTap,
        onPlayerStateChanged: () {
          if (mounted) setState(() {});
        },
        onPlayingFromTap: (playlistId, isRadio, artistName) {
          // Close player sheet
          _overlayKey.currentState?.handleBack();

          if (isRadio) {
            // Switch to Home tab (index 0)
            setState(() => _selectedIndex = 0);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final nav = _navigatorKeys[0].currentState;
              if (nav != null) {
                // Pop any sub-routes currently on top of the Home tab navigator
                nav.popUntil((route) => route.isFirst);
                
                final audioService = Provider.of<AudioPlayerService>(context, listen: false);
                nav.push(
                  MaterialPageRoute(
                    builder: (context) => AllStationsPage(stations: audioService.allRadios),
                  ),
                );
              }
            });
          } else if (artistName != null) {
            // Switch to Library tab (index 2)
            setState(() => _selectedIndex = 2);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              // Switch tab inside Library tab to Artists (index 1)
              _libraryKey.currentState?.switchTab(1);
              final nav = _navigatorKeys[2].currentState;
              if (nav != null) {
                nav.popUntil((route) => route.isFirst);
                
                final audioService = Provider.of<AudioPlayerService>(context, listen: false);
                final songs = audioService.getSongsByArtist(artistName);
                final artwork = audioService.getArtistArtwork(artistName);
                
                nav.push(
                  MaterialPageRoute(
                    builder: (context) => ArtistPage(
                      artistName: artistName,
                      songs: songs,
                      artistArtwork: artwork,
                    ),
                  ),
                );
              }
            });
          } else if (playlistId != null) {
            // Switch to Library tab (index 2)
            setState(() => _selectedIndex = 2);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              // Switch tab inside Library tab to Playlists (index 0)
              _libraryKey.currentState?.switchTab(0);
              
              final nav = _navigatorKeys[2].currentState;
              if (nav != null) {
                // Pop any sub-routes on top of Library first
                nav.popUntil((route) => route.isFirst);

                if (playlistId == 'offline') {
                  nav.push(
                    MaterialPageRoute(
                      builder: (context) => const PlaylistPage(
                        playlistId: 'offline',
                        title: 'Offline',
                        icon: Icons.offline_pin,
                      ),
                    ),
                  );
                } else if (playlistId == 'liked') {
                  nav.push(
                    MaterialPageRoute(
                      builder: (context) => const PlaylistPage(
                        playlistId: 'liked',
                        title: 'Liked Songs',
                        icon: Icons.favorite,
                        allowReorder: true,
                      ),
                    ),
                  );
                } else {
                  final audioService = Provider.of<AudioPlayerService>(context, listen: false);
                  final playlistName = audioService.currentPlaylistName ?? 'Playlist';
                  nav.push(
                    MaterialPageRoute(
                      builder: (context) => PlaylistPage(
                        playlistId: playlistId,
                        title: playlistName,
                        icon: Icons.playlist_play_rounded,
                        allowReorder: true,
                      ),
                    ),
                  );
                }
              }
            });
          } else {
            // Default to Library tab
            setState(() => _selectedIndex = 2);
          }
        },
        hideOfflineIndicator:
            _isOnSubPage || _selectedIndex == 1,
        child: IndexedStack(
          index: _selectedIndex,
          children: List.generate(4, (index) {
            return RepaintBoundary(
              child: TickerMode(
                enabled: _selectedIndex == index,
                child: Navigator(
                  key: _navigatorKeys[index],
                  observers: [_navigatorObservers[index]],
                  onGenerateInitialRoutes: (navigator, initialRoute) {
                    return [
                      PageRouteBuilder(
                        pageBuilder: (context, animation, secondaryAnimation) =>
                            _pages[index],
                        settings: RouteSettings(name: '/root_$index'),
                        transitionDuration: Duration.zero,
                        transitionsBuilder: (context, animation, secondaryAnimation, child) {
                          return child;
                        },
                      ),
                    ];
                  },
                ),
              ),
            );
          }),
        ),
      ),
    );

        final drawerChild = RepaintBoundary(
          child: SizedBox(
            width: drawerWidth,
            height: double.infinity,
            child: _buildProfileDrawer(context, drawerWidth),
          ),
        );
        final appChild = RepaintBoundary(child: mainScaffold);

        return AnimatedBuilder(
          animation: _drawerCtrl,
          builder: (context, child) {
            final progress = _drawerCtrl.value.clamp(0.0, 1.0);
            final isOpen = progress > 0.001;
            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: isOpen
                  ? (details) {
                      final delta = details.delta.dx / drawerWidth;
                      _drawerCtrl.value =
                          (_drawerCtrl.value + delta).clamp(0.0, 1.0);
                    }
                  : null,
              onHorizontalDragEnd: isOpen
                  ? (details) {
                      final vx =
                          details.velocity.pixelsPerSecond.dx / drawerWidth;
                      if (vx < -1.2 || _drawerCtrl.value < 0.65) {
                        _closeDrawer(velocity: vx);
                      } else {
                        _animateDrawerTo(1.0, velocity: vx);
                      }
                    }
                  : null,
              child: Stack(
                children: [
                  if (isOpen)
                    Transform.translate(
                      offset: Offset((progress - 1.0) * drawerWidth, 0),
                      child: drawerChild,
                    ),
                  Transform.translate(
                    offset: isOpen
                        ? Offset(progress * drawerWidth, 0)
                        : Offset.zero,
                    child: Stack(
                      children: [
                        IgnorePointer(ignoring: isOpen, child: child!),
                        if (isOpen)
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _closeDrawer(),
                              child: ColoredBox(
                                color: Colors.black
                                    .withValues(alpha: 0.45 * progress),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
          child: appChild,
        );
      }),
    );
  }

  Widget _buildProfileDrawer(BuildContext context, double drawerWidth) {
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Material(
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(24),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _pushOnHome(const ProfilePage()),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            shape: BoxShape.circle,
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: (_profileAvatarPath != null &&
                                  _profileAvatarPath!.isNotEmpty)
                              ? Image.file(
                                  File(_profileAvatarPath!),
                                  width: 52,
                                  height: 52,
                                  cacheWidth: 156,
                                  cacheHeight: 156,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Icon(
                                    UserProfilePrefs
                                        .avatarIcons[_profileIconIndex],
                                    size: 26,
                                    color: scheme.onPrimaryContainer,
                                  ),
                                )
                              : Icon(
                                  UserProfilePrefs
                                      .avatarIcons[_profileIconIndex],
                                  size: 26,
                                  color: scheme.onPrimaryContainer,
                                ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _profileName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: scheme.onSurface,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                ),
                              ),
                              if (_profileVibe.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: scheme.tertiaryContainer,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    _profileVibe,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: scheme.onTertiaryContainer,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 22,
                          color: scheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Divider(
                height: 1,
                thickness: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
              const SizedBox(height: 14),
              SquishyActionButton(
                height: 52,
                icon: const Icon(Icons.insights_rounded, size: 20),
                label: const Text('Rewind'),
                backgroundColor: scheme.primaryContainer,
                foregroundColor: scheme.onPrimaryContainer,
                onTap: () => _pushOnHome(const WrappedPage()),
              ),
              const SizedBox(height: 8),
              ExpressiveButtonRow(
                height: 50,
                leftFlex: 1.0,
                rightFlex: 1.35,
                left: SquishyButtonParams(
                  icon: const Icon(Icons.history_rounded, size: 19),
                  label: const Text('History'),
                  backgroundColor: scheme.secondaryContainer,
                  foregroundColor: scheme.onSecondaryContainer,
                  onTap: () => _pushOnHome(const RecentsPage()),
                ),
                right: SquishyButtonParams(
                  icon: const Icon(Icons.album_rounded, size: 19),
                  label: const Text('Releases'),
                  backgroundColor: scheme.surfaceContainerHigh,
                  foregroundColor: scheme.onSurface,
                  onTap: () => _pushOnHome(const LatestReleasesPage()),
                ),
              ),
              const Spacer(),
              Divider(
                height: 1,
                thickness: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
              const SizedBox(height: 14),
              SquishyActionButton(
                height: 48,
                icon: const Icon(Icons.settings_rounded, size: 19),
                label: const Text('Settings'),
                backgroundColor: scheme.surfaceContainerHigh,
                foregroundColor: scheme.onSurfaceVariant,
                onTap: () {
                  _drawerCtrl.stop();
                  _drawerCtrl.value = 0.0;
                  setState(() => _selectedIndex = 3);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OverlayNavigatorObserver extends NavigatorObserver {
  final VoidCallback onStackChanged;

  _OverlayNavigatorObserver({required this.onStackChanged});

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    onStackChanged();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    onStackChanged();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    onStackChanged();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    onStackChanged();
  }
}
