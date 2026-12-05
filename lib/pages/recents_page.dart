import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/recently_played_item.dart';
import '../services/artwork_validator.dart';
import '../services/audio_service.dart';
import '../services/radio_playback_guard.dart';
import '../widgets/bouncy_tab_bar.dart';
import '../widgets/voxel_toast.dart';
import 'artist_page.dart';
import 'home_page.dart';
import 'playlist_page.dart';

class RecentsPage extends StatefulWidget {
  const RecentsPage({super.key});

  @override
  State<RecentsPage> createState() => _RecentsPageState();
}

class _RecentsPageState extends State<RecentsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  static const List<String> _filters = [
    'All',
    'Songs',
    'Artists',
    'Radios',
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _filters.length, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging && mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  bool _matchesFilter(RecentlyPlayedItem item, String filter) {
    switch (filter) {
      case 'Songs':
        return item.type == 'song';
      case 'Artists':
        return item.type == 'artist' || item.id.startsWith('artist-');
      case 'Radios':
        return item.type == 'radio';
      default:
        return true;
    }
  }

  String _dateGroupLabel(int timestampMs) {
    if (timestampMs <= 0) return 'Earlier';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final itemDay = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(itemDay).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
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
    return '${weekdays[dt.weekday - 1]}, ${dt.day} ${months[dt.month - 1]} ${dt.year}';
  }

  Future<void> _handleTap(
    BuildContext context,
    AudioPlayerService audioService,
    RecentlyPlayedItem item,
  ) async {
    if (item.type == 'artist' || item.id.startsWith('artist-')) {
      final artistName = item.title.startsWith('artist-')
          ? item.title.replaceFirst('artist-', '')
          : (item.id.startsWith('artist-')
              ? item.id.replaceFirst('artist-', '')
              : item.title);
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
          if (context.mounted) VoxelToast.show(context, blockReason);
          return;
        }
        audioService.playRadioStation(item.radioStation!);
      }
    } else if (item.type == 'song') {
      audioService.playFile(File(item.id));
    }
  }

  Widget _buildLeading(
    BuildContext context,
    AudioPlayerService audioService,
    RecentlyPlayedItem item,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final isArtist = item.type == 'artist' || item.id.startsWith('artist-');
    final artistName = item.title.startsWith('artist-')
        ? item.title.replaceFirst('artist-', '')
        : (item.id.startsWith('artist-')
            ? item.id.replaceFirst('artist-', '')
            : item.title);

    final effectiveArtwork = item.artwork.isNotEmpty
        ? item.artwork
        : (isArtist ? (audioService.getArtistArtwork(artistName) ?? '') : '');

    Color bg = scheme.surfaceContainerHigh;
    Color fg = scheme.primary;
    IconData icon = Icons.music_note_rounded;
    if (item.id == 'liked') {
      bg = scheme.primaryContainer;
      fg = bg.computeLuminance() > 0.5 ? Colors.black : Colors.white;
      icon = Icons.favorite_rounded;
    } else if (item.id == 'offline') {
      bg = scheme.secondaryContainer;
      fg = bg.computeLuminance() > 0.5 ? Colors.black : Colors.white;
      icon = Icons.offline_pin_rounded;
    } else if (item.type == 'playlist') {
      icon = Icons.queue_music_rounded;
    } else if (item.type == 'radio') {
      icon = Icons.radio_rounded;
    } else if (isArtist) {
      icon = Icons.person_rounded;
    }

    Widget fallback = Container(
      width: 52,
      height: 52,
      color: bg,
      child: Icon(icon, color: fg, size: 24),
    );

    Widget content = fallback;
    if (effectiveArtwork.isNotEmpty) {
      if (effectiveArtwork.startsWith('http://') ||
          effectiveArtwork.startsWith('https://')) {
        if (isValidArtwork(effectiveArtwork)) {
          content = CachedNetworkImage(
            imageUrl: effectiveArtwork,
            width: 52,
            height: 52,
            memCacheWidth: 160,
            memCacheHeight: 160,
            fit: BoxFit.cover,
            errorWidget: (_, __, ___) => fallback,
          );
        }
      } else {
        content = Image.file(
          File(effectiveArtwork),
          width: 52,
          height: 52,
          cacheWidth: 160,
          cacheHeight: 160,
          filterQuality: FilterQuality.low,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => fallback,
        );
      }
    }

    if (isArtist) {
      return ClipOval(child: SizedBox(width: 52, height: 52, child: content));
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(width: 52, height: 52, child: content),
    );
  }

  Widget _buildFilterTabPage(
    BuildContext context,
    AudioPlayerService audioService,
    ColorScheme scheme,
    String filter,
  ) {
    final items = audioService.recentlyPlayedItems
        .where((item) => _matchesFilter(item, filter))
        .toList();

    final List<({String? header, RecentlyPlayedItem? item})> rows = [];
    String? lastGroup;
    for (final item in items) {
      final group = _dateGroupLabel(item.timestamp);
      if (group != lastGroup) {
        rows.add((header: group, item: null));
        lastGroup = group;
      }
      rows.add((header: null, item: item));
    }

    if (rows.isEmpty) {
      return Center(
        child: Text(
          'No recent listening history yet',
          style: TextStyle(
            color: scheme.onSurfaceVariant,
            fontSize: 15,
          ),
        ),
      );
    }

    return ListView.builder(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).padding.bottom + 24,
      ),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        if (row.header != null) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
            child: Text(
              row.header!,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
          );
        }
        final item = row.item!;
        final title = item.id == 'offline' ? 'Offline' : item.title;
        final typeTag = (item.type == 'artist' || item.id.startsWith('artist-'))
            ? 'Artist'
            : (item.type == 'radio'
                ? 'Radio'
                : (item.type == 'playlist' ? 'Playlist' : 'Song'));
        final sub = item.subtitle.isNotEmpty
            ? '${item.subtitle} • $typeTag'
            : typeTag;

        return InkWell(
          onTap: () => _handleTap(context, audioService, item),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                _buildLeading(context, audioService, item),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          'History',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(52),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: BouncyMorphingTabBar(
              controller: _tabController,
              tabs: _filters,
              selectedIndex: _tabController.index,
              onTabChanged: (index) {
                setState(() {});
              },
            ),
          ),
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: _filters
            .map((filter) =>
                _buildFilterTabPage(context, audioService, scheme, filter))
            .toList(),
      ),
    );
  }
}
