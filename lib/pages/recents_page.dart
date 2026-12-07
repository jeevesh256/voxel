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
  double? _dragStartX;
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

  @override
  Widget build(BuildContext context) {
    final items = context.select<AudioPlayerService, List<RecentlyPlayedItem>>(
      (s) => s.recentlyPlayedItems,
    );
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
              onTabChanged: (_) {},
            ),
          ),
        ),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (details) {
          _dragStartX = details.globalPosition.dx;
        },
        onHorizontalDragEnd: (details) {
          if (_dragStartX != null) {
            final screenWidth = MediaQuery.sizeOf(context).width;
            if (_dragStartX! < 40.0 || _dragStartX! > screenWidth - 40.0) {
              return;
            }
          }

          final vx = details.primaryVelocity ?? 0;
          final current = _tabController.index;
          final int next;
          const thresholdVelocity = 900.0;
          if (vx < -thresholdVelocity && current < _filters.length - 1) {
            next = current + 1;
          } else if (vx > thresholdVelocity && current > 0) {
            next = current - 1;
          } else {
            return;
          }
          _tabController.animateTo(next);
        },
        child: TabBarView(
          controller: _tabController,
          physics: const NeverScrollableScrollPhysics(),
          children: _filters
              .map(
                (filter) => _HistoryTabPage(
                  key: ValueKey<String>(filter),
                  filter: filter,
                  allItems: items,
                  matchesFilter: _matchesFilter,
                  dateGroupLabel: _dateGroupLabel,
                  buildLeading: _buildLeading,
                  onTapItem: _handleTap,
                ),
              )
              .toList(),
        ),
      ),
    );
  }
}

class _HistoryTabPage extends StatefulWidget {
  final String filter;
  final List<RecentlyPlayedItem> allItems;
  final bool Function(RecentlyPlayedItem, String) matchesFilter;
  final String Function(int) dateGroupLabel;
  final Widget Function(BuildContext, AudioPlayerService, RecentlyPlayedItem)
      buildLeading;
  final Future<void> Function(
    BuildContext,
    AudioPlayerService,
    RecentlyPlayedItem,
  ) onTapItem;

  const _HistoryTabPage({
    super.key,
    required this.filter,
    required this.allItems,
    required this.matchesFilter,
    required this.dateGroupLabel,
    required this.buildLeading,
    required this.onTapItem,
  });

  @override
  State<_HistoryTabPage> createState() => _HistoryTabPageState();
}

class _HistoryTabPageState extends State<_HistoryTabPage>
    with AutomaticKeepAliveClientMixin {
  late List<({String? header, RecentlyPlayedItem? item})> _rows;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _rebuildRows();
  }

  @override
  void didUpdateWidget(covariant _HistoryTabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.allItems, widget.allItems) ||
        oldWidget.allItems.length != widget.allItems.length ||
        oldWidget.filter != widget.filter) {
      _rebuildRows();
    }
  }

  void _rebuildRows() {
    final items = widget.allItems
        .where((item) => widget.matchesFilter(item, widget.filter))
        .toList();
    final List<({String? header, RecentlyPlayedItem? item})> rows = [];
    String? lastGroup;
    for (final item in items) {
      final group = widget.dateGroupLabel(item.timestamp);
      if (group != lastGroup) {
        rows.add((header: group, item: null));
        lastGroup = group;
      }
      rows.add((header: null, item: item));
    }
    _rows = rows;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final scheme = Theme.of(context).colorScheme;
    final audioService = context.read<AudioPlayerService>();

    if (_rows.isEmpty) {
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

    return RepaintBoundary(
      child: ListView.builder(
        padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom + 24,
        ),
        itemCount: _rows.length,
        itemBuilder: (context, index) {
          final row = _rows[index];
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
          final typeTag =
              (item.type == 'artist' || item.id.startsWith('artist-'))
                  ? 'Artist'
                  : (item.type == 'radio'
                      ? 'Radio'
                      : (item.type == 'playlist' ? 'Playlist' : 'Song'));
          final sub = item.subtitle.isNotEmpty
              ? '${item.subtitle} • $typeTag'
              : typeTag;

          return InkWell(
            onTap: () => widget.onTapItem(context, audioService, item),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  widget.buildLeading(context, audioService, item),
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
      ),
    );
  }
}
