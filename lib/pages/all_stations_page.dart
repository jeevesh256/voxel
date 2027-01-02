import 'dart:ui' show ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material3_expressive_loading_indicator/material3_expressive_loading_indicator.dart';
import '../models/radio_station.dart';
import '../models/settings_model.dart';
import '../services/audio_service.dart';
import '../services/radio_playback_guard.dart';
import '../widgets/voxel_toast.dart';
import '../widgets/radio_menu_sheet.dart';
import 'package:provider/provider.dart';
import '../services/artwork_validator.dart';
import '../services/radio_browser_service.dart';

// _isValidArtwork has been replaced by global isValidArtwork from services/artwork_validator.dart

class AllStationsPage extends StatefulWidget {
  final List<RadioStation> stations;
  const AllStationsPage({super.key, required this.stations});

  @override
  State<AllStationsPage> createState() => _AllStationsPageState();
}

class _AllStationsPageState extends State<AllStationsPage> {
  final ScrollController _scrollController = ScrollController();
  List<RadioStation> _stations = [];
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _stations = widget.stations;
    if (_stations.isEmpty) {
      _loadStations();
    }
  }

  Future<void> _loadStations() async {
    setState(() => _isLoading = true);
    try {
      final stations = await RadioBrowserService().fetchTopStations(limit: 200);
      if (mounted) {
        setState(() {
          _stations = stations;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Widget _buildHeroHeader(List<RadioStation> activeStations) {
    final accentColor = Theme.of(context).colorScheme.primary;
    final stationCount = activeStations.length;
    final artUrls = activeStations
        .map((s) => s.artworkUrl)
        .where(isValidArtwork)
        .take(4)
        .toList();

    Widget background;
    if (artUrls.length >= 4) {
      Widget buildTile(String url) => Expanded(
            child: CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              memCacheWidth: 360,
              memCacheHeight: 360,
              filterQuality: FilterQuality.low,
              errorWidget: (_, __, ___) => _buildFallbackArt(context),
              placeholder: (_, __) => Container(color: Colors.grey[900]),
            ),
          );
      background = FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: 400,
          height: 400,
          child: Column(
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [buildTile(artUrls[0]), buildTile(artUrls[1])],
                ),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [buildTile(artUrls[2]), buildTile(artUrls[3])],
                ),
              ),
            ],
          ),
        ),
      );
    } else if (artUrls.isNotEmpty) {
      background = CachedNetworkImage(
        imageUrl: artUrls.first,
        fit: BoxFit.cover,
        memCacheWidth: 600,
        filterQuality: FilterQuality.low,
        errorWidget: (_, __, ___) => _buildFallbackArt(context),
        placeholder: (_, __) => Container(color: Colors.grey[900]),
      );
    } else {
      background = Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              accentColor.withValues(alpha: 0.28),
              Colors.black,
            ],
          ),
        ),
        child: Center(
          child: Icon(
            Icons.radio_rounded,
            size: 120,
            color: accentColor.withValues(alpha: 0.18),
          ),
        ),
      );
    }

    final surface = Theme.of(context).colorScheme.surface;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.grey[900]!,
                  surface,
                ],
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                background,

                // Subtle feathered blur over the lower edge (identical to ArtistPage)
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

                // Gradient overlay melting smoothly into the page surface
                Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.35, 0.68, 0.88, 1.0],
                      colors: [
                        Colors.black.withValues(alpha: 0.14),
                        surface.withValues(alpha: 0.22),
                        surface.withValues(alpha: 0.78),
                        surface,
                        surface,
                      ],
                    ),
                  ),
                ),

                // Seal bottom edge against subpixel artwork bleed during scroll
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: -1,
                  height: 6,
                  child: ColoredBox(color: surface),
                ),
              ],
            ),
          ),
        Positioned(
          left: 24,
          right: 24,
          bottom: 24,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Radio Stations',
                style: TextStyle(
                  fontSize: 44,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  letterSpacing: -1.0,
                  height: 1.0,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    'Live Radio',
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
                  Text(
                    '$stationCount ${stationCount == 1 ? 'station' : 'stations'}',
                    style: TextStyle(
                      color: Colors.grey[400],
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
    );
  }

  Future<void> _playStation(
    RadioStation station,
    AudioPlayerService audioService,
  ) async {
    final blockReason = await RadioPlaybackGuard.blockingMessage();
    if (!mounted) return;
    if (blockReason != null) {
      VoxelToast.show(context, blockReason);
      return;
    }
    audioService.playRadioStation(station);
  }

  Widget _buildFallbackArt(BuildContext context) {
    return Container(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Center(
        child: Icon(
          Icons.radio_rounded,
          color: Theme.of(context).colorScheme.onPrimaryContainer,
          size: 24,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();
    final activeStations = _stations.where((s) => !audioService.isRadioHidden(s.id)).toList();

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight + 12),
        child: AnimatedBuilder(
          animation: _scrollController,
          builder: (context, _) {
            final opacity = ((_scrollController.hasClients
                        ? _scrollController.offset
                        : 0.0) /
                    320.0)
                .clamp(0.0, 1.0);
            return AppBar(
              backgroundColor: Theme.of(context).colorScheme.surface.withOpacity(opacity),
              elevation: 0,
              surfaceTintColor: Colors.transparent,
              toolbarHeight: kToolbarHeight + 12,
              leading: IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.pop(context),
              ),
              title: opacity > 0.5
                  ? Text(
                      'Radio Stations',
                      style: TextStyle(
                        color: Colors.white.withOpacity(
                            ((opacity - 0.5) * 2).clamp(0.0, 1.0)),
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : null,
            );
          },
        ),
      ),
      body: CustomScrollView(
        controller: _scrollController,
        slivers: [
          // Hero header
          SliverAppBar(
            primary: false,
            toolbarHeight: 0,
            automaticallyImplyLeading: false,
            expandedHeight: 400,
            stretch: true,
            backgroundColor: Theme.of(context).colorScheme.surface,
            elevation: 0,
            flexibleSpace: FlexibleSpaceBar(
              collapseMode: CollapseMode.pin,
              stretchModes: const [StretchMode.zoomBackground],
              background: _buildHeroHeader(activeStations),
            ),
          ),
          if (_isLoading)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(48.0),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: ExpressiveLoadingIndicator(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ),
            )
          else
            DecoratedSliver(
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
              ),
              sliver: SliverPadding(
                padding: EdgeInsets.only(
                  top: 12.0,
                  bottom: MediaQuery.of(context).padding.bottom + 16.0,
                ),
                sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final station = activeStations[index];
                    final hasArt = isValidArtwork(station.artworkUrl);
                    final isRadioActive = audioService.isRadioPlaying &&
                        audioService.currentRadioStation?.id == station.id;
                    return GestureDetector(
                      onTap: () => _playStation(station, audioService),
                      onLongPress: () {
                        final settings = Provider.of<SettingsModel>(context, listen: false);
                        if (settings.hapticsEnabled && settings.hapticsOnLongPress) {
                          HapticFeedback.mediumImpact();
                        }
                        _showRadioOptions(context, station, audioService);
                      },
                      behavior: HitTestBehavior.opaque,
                      child: Padding(
                        padding: const EdgeInsets.only(
                            left: 24, right: 8, top: 8, bottom: 8),
                        child: Row(
                          children: [
                            Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                clipBehavior: Clip.antiAlias,
                                child: hasArt
                                    ? CachedNetworkImage(
                                        imageUrl: station.artworkUrl,
                                        fit: BoxFit.cover,
                                        memCacheWidth: 150,
                                        memCacheHeight: 150,
                                        filterQuality: FilterQuality.low,
                                        errorWidget: (_, __, ___) => _buildFallbackArt(context),
                                        placeholder: (_, __) => _buildFallbackArt(context),
                                      )
                                    : _buildFallbackArt(context),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    station.name,
                                    style: TextStyle(
                                      color: isRadioActive
                                          ? Theme.of(context).colorScheme.primary
                                          : Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    station.genre,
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
                            IconButton(
                              icon: const Icon(Icons.more_vert, color: Colors.white70),
                              onPressed: () {
                                _showRadioOptions(context, station, audioService);
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                  childCount: activeStations.length,
                ),
              ),
            ),
          ),
        ],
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
}
