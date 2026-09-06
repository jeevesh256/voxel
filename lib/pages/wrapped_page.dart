import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:m3e_buttons/m3e_buttons.dart';
import '../services/audio_service.dart';
import '../services/artwork_validator.dart';
import '../services/radio_playback_guard.dart';
import '../widgets/voxel_toast.dart';

class WrappedPage extends StatefulWidget {
  const WrappedPage({super.key});

  @override
  State<WrappedPage> createState() => _WrappedPageState();
}

class _WrappedPageState extends State<WrappedPage> {
  static final RegExp _cleanArtistRegex = RegExp(r'\s*\([^)]*\)|\s*\[[^\]]*\]');
  static final RegExp _splitArtistRegex = RegExp(r'\s*,\s*|\s*&\s*|\s+(?:feat\.?|ft\.?|x|vs\.?)\s+', caseSensitive: false);
  static final RegExp _songCountRegex = RegExp(r'^\d+\s*songs?$', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();
    final items = audioService.recentlyPlayedItems;

    // Listening Time calculation
    double totalSecs = 0;
    for (final item in items) {
      if (item.durationSeconds != null && item.durationSeconds! > 0) {
        totalSecs += item.durationSeconds!;
      }
    }

    String timeNumStr = '0';
    String timeUnitStr = 'mins';
    if (totalSecs > 0) {
      final totalMins = (totalSecs / 60.0).floor();
      timeNumStr = totalMins < 1 ? '< 1' : '$totalMins';
      timeUnitStr = 'mins';
    }
    final timeStr = '$timeNumStr $timeUnitStr';

    // Top Artists (by listening time in seconds, splitting compound artist names)
    List<String> splitCompoundArtists(String raw) {
      final clean = raw.replaceAll(_cleanArtistRegex, '').trim();
      return clean
          .split(_splitArtistRegex)
          .map((a) => a.trim())
          .where((a) => a.isNotEmpty)
          .toList();
    }

    final Map<String, double> artistSecs = {};
    for (final item in items) {
      // Exclude radios and playlists from Top Artists calculation
      if (item.type == 'radio' || item.type == 'playlist') continue;

      String rawArtist = '';
      if (item.type == 'artist') {
        rawArtist = item.title.startsWith('artist-')
            ? item.title.replaceFirst('artist-', '')
            : (item.id.startsWith('artist-') ? item.id.replaceFirst('artist-', '') : item.title);
      } else if (item.type == 'song' && item.subtitle.isNotEmpty) {
        rawArtist = item.subtitle;
      }

      if (rawArtist.isNotEmpty) {
        final secs = (item.durationSeconds != null && item.durationSeconds! > 0)
            ? item.durationSeconds!.toDouble()
            : 120.0;
        final splitList = splitCompoundArtists(rawArtist);
        for (final artistName in splitList) {
          final isSongCountLabel = _songCountRegex.hasMatch(artistName);
          final isUnknownArtist = artistName.trim().toLowerCase() == 'unknown artist';
          if (!isSongCountLabel && !isUnknownArtist) {
            artistSecs[artistName] = (artistSecs[artistName] ?? 0) + secs;
          }
        }
      }
    }
    final sortedArtists = artistSecs.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // Top Genre
    final Map<String, int> genreCounts = {};
    for (final item in items) {
      if (item.type == 'radio' && item.subtitle.isNotEmpty) {
        genreCounts[item.subtitle] = (genreCounts[item.subtitle] ?? 0) + 1;
      }
    }
    String topGenre = 'Pop';
    if (genreCounts.isNotEmpty) {
      final sortedGenres = genreCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      topGenre = sortedGenres.first.key;
    }
    // Monthly Playtime Calculation (Jan - Dec)
    final Map<int, double> monthlySecs = {for (int m = 1; m <= 12; m++) m: 0.0};
    for (final item in items) {
      if (item.timestamp > 0) {
        final dt = DateTime.fromMillisecondsSinceEpoch(item.timestamp);
        final secs = (item.durationSeconds != null && item.durationSeconds! > 0)
            ? (item.durationSeconds! * item.playCount).toDouble()
            : (120.0 * item.playCount);
        monthlySecs[dt.month] = (monthlySecs[dt.month] ?? 0) + secs;
      }
    }
    int peakMonth = 1;
    double maxMonthSecs = 0;
    monthlySecs.forEach((m, secs) {
      if (secs > maxMonthSecs) {
        maxMonthSecs = secs;
        peakMonth = m;
      }
    });

    final monthNames = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    // Filter Top Tracks & Radios
    final topAudioItems = items
        .where((i) => i.type == 'song' || i.type == 'radio')
        .toList()
      ..sort((a, b) {
        if (a.playCount != b.playCount) {
          return b.playCount.compareTo(a.playCount);
        }
        final aSecs = a.durationSeconds ?? 0;
        final bSecs = b.durationSeconds ?? 0;
        return bSecs.compareTo(aSecs);
      });

    // Header artworks: Left = Top Song/Radio artwork, Right = Top Artist artwork
    String? leftHeaderArtwork;
    String? rightHeaderArtwork;

    // Try finding artwork from top track or its artist
    for (final item in topAudioItems) {
      String art = item.artwork;
      if (art.isEmpty && item.subtitle.isNotEmpty) {
        art = audioService.getArtistArtwork(item.subtitle) ?? '';
      }
      if (art.isNotEmpty && isValidArtwork(art)) {
        leftHeaderArtwork = art;
        break;
      }
    }

    // Try finding artwork for top artist
    if (sortedArtists.isNotEmpty) {
      final topArtistName = sortedArtists.first.key;
      final art = audioService.getArtistArtwork(topArtistName);
      if (art != null && art.isNotEmpty) {
        rightHeaderArtwork = art;
      }
    }

    // Collect all valid unique artworks from items & artists to fill any missing slot
    final List<String> fallbackArtworks = <String>[];
    for (final item in items) {
      String art = item.artwork;
      if (art.isEmpty) {
        if (item.type == 'artist') {
          art = audioService.getArtistArtwork(item.title) ?? '';
        } else if (item.subtitle.isNotEmpty) {
          art = audioService.getArtistArtwork(item.subtitle) ?? '';
        }
      }
      if (art.isNotEmpty && !fallbackArtworks.contains(art)) {
        fallbackArtworks.add(art);
      }
    }
    // Add artworks from any known artists as fallback
    for (final entry in sortedArtists) {
      final art = audioService.getArtistArtwork(entry.key);
      if (art != null && art.isNotEmpty && !fallbackArtworks.contains(art)) {
        fallbackArtworks.add(art);
      }
    }

    // Assign fallbacks if missing, ensuring left != right if possible
    if (leftHeaderArtwork == null || leftHeaderArtwork.isEmpty) {
      if (fallbackArtworks.isNotEmpty) {
        leftHeaderArtwork = fallbackArtworks.first;
      }
    }
    if (rightHeaderArtwork == null || rightHeaderArtwork.isEmpty) {
      for (final art in fallbackArtworks) {
        if (art != leftHeaderArtwork) {
          rightHeaderArtwork = art;
          break;
        }
      }
      if ((rightHeaderArtwork == null || rightHeaderArtwork.isEmpty) && fallbackArtworks.isNotEmpty) {
        rightHeaderArtwork = fallbackArtworks.first;
      }
    }

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: scheme.onSurface, size: 20),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'REWIND',
          style: TextStyle(
            color: scheme.onSurface,
            fontSize: 14,
            fontWeight: FontWeight.w900,
            letterSpacing: 2.0,
          ),
        ),
        centerTitle: true,
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight - 16),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Header Poster Title & Artworks
                        SizedBox(
                          height: 140,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                               Transform.rotate(
                                angle: -0.06,
                                child: Container(
                                  width: 85,
                                  height: 120,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    color: scheme.surfaceContainerHighest,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(16),
                                    child: (leftHeaderArtwork != null && leftHeaderArtwork.isNotEmpty)
                                        ? _buildSafeArtwork(
                                            leftHeaderArtwork,
                                            size: 85,
                                            fallbackIcon: Icons.music_note_rounded,
                                            fallbackBg: scheme.primaryContainer,
                                            fallbackIconColor: scheme.onPrimaryContainer,
                                          )
                                        : Container(
                                            width: 85,
                                            height: 120,
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                colors: [scheme.primary, scheme.tertiary],
                                                begin: Alignment.topLeft,
                                                end: Alignment.bottomRight,
                                              ),
                                            ),
                                            child: Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                Container(
                                                  width: 54,
                                                  height: 54,
                                                  decoration: BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    color: Colors.black.withValues(alpha: 0.8),
                                                    border: Border.all(color: Colors.white24, width: 2),
                                                  ),
                                                  child: Center(
                                                    child: Container(
                                                      width: 18,
                                                      height: 18,
                                                      decoration: BoxDecoration(
                                                        shape: BoxShape.circle,
                                                        color: scheme.primary,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                  ),
                                ),
                              ),

                              Expanded(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        'MY',
                                        style: TextStyle(
                                          color: scheme.primary,
                                          fontSize: 32,
                                          fontWeight: FontWeight.w900,
                                          height: 0.85,
                                          letterSpacing: -1.2,
                                        ),
                                      ),
                                      Text(
                                        'MUSIC',
                                        style: TextStyle(
                                          color: scheme.primary,
                                          fontSize: 38,
                                          fontWeight: FontWeight.w900,
                                          height: 0.85,
                                          letterSpacing: -1.5,
                                        ),
                                      ),
                                      Text(
                                        'YEAR',
                                        style: TextStyle(
                                          color: scheme.primary,
                                          fontSize: 38,
                                          fontWeight: FontWeight.w900,
                                          height: 0.85,
                                          letterSpacing: -1.5,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '2026',
                                        style: TextStyle(
                                          color: scheme.onSurfaceVariant,
                                          fontSize: 20,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 2.0,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                              Transform.rotate(
                                angle: 0.06,
                                child: Container(
                                  width: 85,
                                  height: 120,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    color: scheme.surfaceContainerHighest,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(16),
                                    child: (rightHeaderArtwork != null && rightHeaderArtwork.isNotEmpty)
                                        ? _buildSafeArtwork(
                                            rightHeaderArtwork,
                                            size: 85,
                                            fallbackIcon: Icons.person_rounded,
                                            fallbackBg: scheme.tertiaryContainer,
                                            fallbackIconColor: scheme.onTertiaryContainer,
                                          )
                                        : Container(
                                            width: 85,
                                            height: 120,
                                            decoration: BoxDecoration(
                                              gradient: LinearGradient(
                                                colors: [scheme.secondary, scheme.primaryContainer],
                                                begin: Alignment.topRight,
                                                end: Alignment.bottomLeft,
                                              ),
                                            ),
                                            child: Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                Icon(
                                                  Icons.graphic_eq_rounded,
                                                  size: 40,
                                                  color: scheme.onSecondaryContainer,
                                                ),
                                              ],
                                            ),
                                          ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 28),

                        // Main Bento Cards Grid
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Left Column (Top Tracks Card + Top Genre Card)
                              Expanded(
                                flex: 5,
                                child: Column(
                                  children: [
                                    // Top Tracks Card
                                    M3EButton(
                                      style: M3EButtonStyle.filled,
                                      shape: M3EButtonShape.round,
                                      decoration: M3EButtonDecoration(
                                        backgroundColor: WidgetStateProperty.all(scheme.surfaceContainerHighest),
                                        padding: const EdgeInsets.all(20),
                                      ),
                                      onPressed: () => _openTracksSheet(
                                        context,
                                        topAudioItems: topAudioItems,
                                        audioService: audioService,
                                        scheme: scheme,
                                      ),
                                      child: SizedBox(
                                        width: double.infinity,
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    'Top tracks',
                                                    style: TextStyle(
                                                      color: scheme.onSurface,
                                                      fontSize: 18,
                                                      fontWeight: FontWeight.w900,
                                                      letterSpacing: -0.5,
                                                    ),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 16),
                                            if (topAudioItems.isEmpty)
                                              Text(
                                                'No tracks recorded yet',
                                                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                                              )
                                            else
                                              ...topAudioItems.take(3).map((track) {
                                                return Padding(
                                                  padding: const EdgeInsets.only(bottom: 12),
                                                  child: Text(
                                                    track.title,
                                                    style: TextStyle(
                                                      color: scheme.onSurface,
                                                      fontSize: 14,
                                                      fontWeight: FontWeight.w800,
                                                      height: 1.15,
                                                    ),
                                                    maxLines: 2,
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                );
                                              }),
                                          ],
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 16),

                                    // Top Genre Card
                                    M3EButton(
                                      style: M3EButtonStyle.filled,
                                      shape: M3EButtonShape.round,
                                      decoration: M3EButtonDecoration(
                                        backgroundColor: WidgetStateProperty.all(scheme.tertiaryContainer),
                                        padding: const EdgeInsets.all(20),
                                      ),
                                      onPressed: () => _openGenreSheet(
                                        context,
                                        topGenre: topGenre,
                                        genreCounts: genreCounts,
                                        scheme: scheme,
                                      ),
                                      child: SizedBox(
                                        width: double.infinity,
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    'Top-Genre',
                                                    style: TextStyle(
                                                      color: scheme.onTertiaryContainer.withValues(alpha: 0.85),
                                                      fontSize: 13,
                                                      fontWeight: FontWeight.w900,
                                                      letterSpacing: 0.5,
                                                    ),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 8),
                                            Text(
                                              topGenre,
                                              style: TextStyle(
                                                color: scheme.onTertiaryContainer,
                                                fontSize: 26,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: -0.8,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 16),

                              // Right Column (Time Listened + Top Artists Card)
                              Expanded(
                                flex: 5,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.only(left: 4, bottom: 20, top: 4),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Time listened',
                                            style: TextStyle(
                                              color: scheme.onSurfaceVariant,
                                              fontSize: 15,
                                              fontWeight: FontWeight.w800,
                                              letterSpacing: -0.2,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            timeStr,
                                            style: TextStyle(
                                              color: scheme.onSurface,
                                              fontSize: 32,
                                              fontWeight: FontWeight.w900,
                                              height: 1.05,
                                              letterSpacing: -1.0,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),

                                    // Top Artists Card
                                    Expanded(
                                      child: M3EButton(
                                        style: M3EButtonStyle.filled,
                                        shape: M3EButtonShape.round,
                                        decoration: M3EButtonDecoration(
                                          backgroundColor: WidgetStateProperty.all(scheme.secondaryContainer),
                                          padding: const EdgeInsets.all(20),
                                        ),
                                        onPressed: () => _openArtistsSheet(
                                          context,
                                          artists: sortedArtists,
                                          audioService: audioService,
                                          scheme: scheme,
                                        ),
                                        child: SizedBox(
                                          width: double.infinity,
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      'Top Artists',
                                                      style: TextStyle(
                                                        color: scheme.onSecondaryContainer,
                                                        fontSize: 18,
                                                        fontWeight: FontWeight.w900,
                                                        letterSpacing: -0.5,
                                                      ),
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 16),
                                              if (sortedArtists.isEmpty)
                                                Text(
                                                  'No top artists yet',
                                                  style: TextStyle(color: scheme.onSecondaryContainer.withValues(alpha: 0.7), fontSize: 13),
                                                )
                                              else
                                                ...sortedArtists.take(3).map((artist) {
                                                  return Padding(
                                                   padding: const EdgeInsets.only(bottom: 12),
                                                   child: Text(
                                                     artist.key,
                                                     style: TextStyle(
                                                       color: scheme.onSecondaryContainer,
                                                       fontSize: 14,
                                                       fontWeight: FontWeight.w800,
                                                       height: 1.15,
                                                     ),
                                                     maxLines: 2,
                                                     overflow: TextOverflow.ellipsis,
                                                   ),
                                                 );
                                                }),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),

                        // Listening Stats Card (Year to Date Bar Visualizer)
                        M3EButton(
                          style: M3EButtonStyle.filled,
                          shape: M3EButtonShape.round,
                          decoration: M3EButtonDecoration(
                            backgroundColor: WidgetStateProperty.all(scheme.surfaceContainerHigh),
                            padding: const EdgeInsets.all(20),
                            borderRadius: 24,
                          ),
                          onPressed: () {},
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Top Header Title (without arrow icon)
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Listening stats',
                                    style: TextStyle(
                                      color: scheme.onSurface,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: -0.5,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Year to Date',
                                    style: TextStyle(
                                      color: scheme.onSurfaceVariant,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),

                              // Metrics Row: Total plays & Avg per day
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Total plays',
                                          style: TextStyle(
                                            color: scheme.onSurfaceVariant,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '${items.fold<int>(0, (sum, i) => sum + i.playCount)}',
                                          style: TextStyle(
                                            color: scheme.onSurface,
                                            fontSize: 22,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Avg per day',
                                          style: TextStyle(
                                            color: scheme.onSurfaceVariant,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          () {
                                            final totalDays = DateTime.now().difference(DateTime(2026, 1, 1)).inDays.clamp(1, 365);
                                            final avgMins = (totalSecs / 60.0 / totalDays).round();
                                            return avgMins < 1 ? '< 1m' : '${avgMins}m';
                                          }(),
                                          style: TextStyle(
                                            color: scheme.onSurface,
                                            fontSize: 22,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 24),

                              // Pill Bar Chart Visualizer for Months (Last 7 Months)
                              SizedBox(
                                height: 85,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: List.generate(7, (index) {
                                    final curMonth = DateTime.now().month;
                                    final m = (curMonth - 6 + index <= 0)
                                        ? curMonth - 6 + index + 12
                                        : curMonth - 6 + index;
                                    final name = monthNames[m - 1];
                                    final secs = monthlySecs[m] ?? 0;
                                    final ratio = maxMonthSecs > 0 ? (secs / maxMonthSecs).clamp(0.12, 1.0) : 0.12;

                                    final isPeak = (m == peakMonth && maxMonthSecs > 0);
                                    final barColor = isPeak
                                        ? scheme.primary
                                        : (secs > 0 ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.25));

                                    return Expanded(
                                      child: Column(
                                        mainAxisAlignment: MainAxisAlignment.end,
                                        children: [
                                          Expanded(
                                            child: Align(
                                              alignment: Alignment.bottomCenter,
                                              child: AnimatedContainer(
                                                duration: const Duration(milliseconds: 300),
                                                width: 22,
                                                height: 52 * ratio,
                                                decoration: BoxDecoration(
                                                  color: barColor,
                                                  borderRadius: BorderRadius.circular(12),
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            name,
                                            style: TextStyle(
                                              color: isPeak
                                                  ? scheme.primary
                                                  : scheme.onSurfaceVariant,
                                              fontSize: 12,
                                              fontWeight: isPeak ? FontWeight.w900 : FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _openTracksSheet(
    BuildContext context, {
    required List<dynamic> topAudioItems,
    required AudioPlayerService audioService,
    required ColorScheme scheme,
  }) {
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Top Tracks',
      barrierColor: Colors.black.withValues(alpha: 0.9),
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (ctx, anim1, anim2) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(ctx).pop(),
            child: SafeArea(
              child: Center(
                child: GestureDetector(
                  onTap: () {}, // Prevent tap inside card from dismissing
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxWidth: 400, maxHeight: 680),
                    margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    child: M3EButton(
                      style: M3EButtonStyle.filled,
                      shape: M3EButtonShape.round,
                      decoration: M3EButtonDecoration(
                        backgroundColor: WidgetStateProperty.all(scheme.surfaceContainerHighest),
                        padding: EdgeInsets.zero,
                        borderRadius: 24,
                      ),
                      onPressed: () {},
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(24),
                        child: Column(
                          children: [
                            // Poster Header Banner
                            Container(
                              width: double.infinity,
                              height: 140,
                              color: scheme.surfaceContainerHigh,
                              child: Stack(
                                children: [
                                  Positioned(
                                    top: -10,
                                    right: -10,
                                    child: Opacity(
                                      opacity: 0.15,
                                      child: Text(
                                        '2026',
                                        style: TextStyle(
                                          fontSize: 100,
                                          fontWeight: FontWeight.w900,
                                          color: scheme.onSurface,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(24, 20, 20, 16),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: scheme.primary,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            'MY TOP SONGS',
                                            style: TextStyle(
                                              color: scheme.onPrimary,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: 1.5,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Top 5 Tracks',
                                          style: TextStyle(
                                            color: scheme.onSurface,
                                            fontSize: 26,
                                            fontWeight: FontWeight.w900,
                                            letterSpacing: -0.8,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Positioned(
                                    top: 12,
                                    right: 12,
                                    child: IconButton(
                                      icon: Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: scheme.onSurface.withValues(alpha: 0.12),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(Icons.close_rounded, color: scheme.onSurface, size: 18),
                                      ),
                                      onPressed: () => Navigator.of(ctx).pop(),
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            // Tracks List in Poster Format
                            Expanded(
                              child: topAudioItems.isEmpty
                                  ? Center(
                                      child: Text(
                                        'No tracks recorded yet',
                                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 14, fontWeight: FontWeight.w700),
                                      ),
                                    )
                                  : ListView.builder(
                                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                                      itemCount: topAudioItems.length.clamp(0, 5),
                                      itemBuilder: (context, index) {
                                        final item = topAudioItems[index];
                                        final playsStr = '${item.playCount} ${item.playCount == 1 ? 'play' : 'plays'}';

                                        return M3EButton(
                                          style: M3EButtonStyle.text,
                                          shape: M3EButtonShape.round,
                                          decoration: const M3EButtonDecoration(
                                            padding: EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                                          ),
                                          onPressed: () async {
                                            if (item.type == 'radio' && item.radioStation != null) {
                                              final blockReason = await RadioPlaybackGuard.blockingMessage();
                                              if (blockReason != null) {
                                                if (context.mounted) VoxelToast.show(context, blockReason);
                                                return;
                                              }
                                              audioService.playRadioStation(item.radioStation!);
                                              if (context.mounted) VoxelToast.show(context, 'Playing ${item.title}');
                                            } else if (item.type == 'song') {
                                              final songFile = File(item.id);
                                              if (songFile.existsSync()) {
                                                audioService.playFileInContext(songFile, [songFile]);
                                                if (context.mounted) VoxelToast.show(context, 'Playing ${item.title}');
                                              }
                                            }
                                          },
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(vertical: 8),
                                            child: Row(
                                              children: [
                                                Text(
                                                  '${index + 1}',
                                                  style: TextStyle(
                                                    color: scheme.onSurface,
                                                    fontSize: 24,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                                const SizedBox(width: 18),
                                                ClipRRect(
                                                  borderRadius: BorderRadius.circular(10),
                                                  child: _buildSafeArtwork(
                                                    item.artwork,
                                                    size: 52,
                                                    fallbackIcon: item.type == 'radio' ? Icons.radio_rounded : Icons.music_note_rounded,
                                                    fallbackBg: scheme.surfaceContainerHighest,
                                                    fallbackIconColor: scheme.onSurfaceVariant,
                                                  ),
                                                ),
                                                const SizedBox(width: 14),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Text(
                                                        item.title,
                                                        style: TextStyle(
                                                          color: scheme.onSurface,
                                                          fontWeight: FontWeight.w900,
                                                          fontSize: 17,
                                                          letterSpacing: -0.3,
                                                        ),
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                      ),
                                                      if (item.subtitle.isNotEmpty)
                                                        Text(
                                                          item.subtitle,
                                                          style: TextStyle(
                                                            color: scheme.onSurfaceVariant,
                                                            fontSize: 13,
                                                            fontWeight: FontWeight.w700,
                                                          ),
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                      Text(
                                                        playsStr,
                                                        style: TextStyle(
                                                          color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                                                          fontSize: 12,
                                                          fontWeight: FontWeight.w600,
                                                        ),
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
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
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (ctx, anim1, anim2, child) {
        return ScaleTransition(
          scale: CurvedAnimation(parent: anim1, curve: Curves.easeOutBack),
          child: FadeTransition(opacity: anim1, child: child),
        );
      },
    );
  }

  void _openArtistsSheet(
    BuildContext context, {
    required List<MapEntry<String, double>> artists,
    required AudioPlayerService audioService,
    required ColorScheme scheme,
  }) {
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Top Artists',
      barrierColor: Colors.black.withValues(alpha: 0.9),
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (ctx, anim1, anim2) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(ctx).pop(),
            child: SafeArea(
              child: Center(
                child: GestureDetector(
                  onTap: () {}, // Prevent tap inside card from dismissing
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxWidth: 400, maxHeight: 680),
                    margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    child: M3EButton(
                      style: M3EButtonStyle.filled,
                      shape: M3EButtonShape.round,
                      decoration: M3EButtonDecoration(
                        backgroundColor: WidgetStateProperty.all(scheme.secondaryContainer),
                        padding: EdgeInsets.zero,
                        borderRadius: 24,
                      ),
                      onPressed: () {},
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(24),
                        child: Column(
                          children: [
                            // Poster Header Banner
                            Container(
                              width: double.infinity,
                              height: 140,
                              color: scheme.secondary,
                              child: Stack(
                                children: [
                                  Positioned(
                                    top: -10,
                                    right: -10,
                                    child: Opacity(
                                      opacity: 0.15,
                                      child: Text(
                                        '2026',
                                        style: TextStyle(
                                          fontSize: 100,
                                          fontWeight: FontWeight.w900,
                                          color: scheme.onSecondary,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(24, 20, 20, 16),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: scheme.onSecondaryContainer,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            'MY TOP ARTISTS',
                                            style: TextStyle(
                                              color: scheme.secondaryContainer,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: 1.5,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Top 5 Artists',
                                          style: TextStyle(
                                            color: scheme.onSecondary,
                                            fontSize: 26,
                                            fontWeight: FontWeight.w900,
                                            letterSpacing: -0.8,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Positioned(
                                    top: 12,
                                    right: 12,
                                    child: IconButton(
                                      icon: Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: scheme.onSecondary.withValues(alpha: 0.2),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(Icons.close_rounded, color: scheme.onSecondary, size: 18),
                                      ),
                                      onPressed: () => Navigator.of(ctx).pop(),
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            // Artists List
                            Expanded(
                              child: artists.isEmpty
                                  ? Center(
                                      child: Text(
                                        'No top artists yet',
                                        style: TextStyle(color: scheme.onSecondaryContainer.withValues(alpha: 0.7), fontSize: 14, fontWeight: FontWeight.w700),
                                      ),
                                    )
                                  : ListView.builder(
                                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                                      itemCount: artists.length.clamp(0, 5),
                                      itemBuilder: (context, index) {
                                        final artist = artists[index];
                                        final artUrl = audioService.getArtistArtwork(artist.key);

                                        return Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 8),
                                          child: Row(
                                            children: [
                                              Text(
                                                '${index + 1}',
                                                style: TextStyle(
                                                  color: scheme.onSecondaryContainer,
                                                  fontSize: 22,
                                                  fontWeight: FontWeight.w900,
                                                ),
                                              ),
                                              const SizedBox(width: 18),
                                              ClipRRect(
                                                borderRadius: BorderRadius.circular(10),
                                                child: _buildSafeArtwork(
                                                  artUrl,
                                                  size: 52,
                                                  fallbackIcon: Icons.person_rounded,
                                                  fallbackBg: scheme.secondaryContainer.withValues(alpha: 0.5),
                                                  fallbackIconColor: scheme.onSecondaryContainer,
                                                ),
                                              ),
                                              const SizedBox(width: 14),
                                              Expanded(
                                                child: Text(
                                                  artist.key,
                                                  style: TextStyle(
                                                    color: scheme.onSecondaryContainer,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 17,
                                                    letterSpacing: -0.3,
                                                  ),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Text(
                                                () {
                                                  final totalMins = (artist.value / 60.0).floor();
                                                  return totalMins < 1 ? '< 1m' : '${totalMins}m';
                                                }(),
                                                style: TextStyle(
                                                  color: scheme.onSecondaryContainer.withValues(alpha: 0.7),
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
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
          ),
        );
      },
      transitionBuilder: (ctx, anim1, anim2, child) {
        return ScaleTransition(
          scale: CurvedAnimation(parent: anim1, curve: Curves.easeOutBack),
          child: FadeTransition(opacity: anim1, child: child),
        );
      },
    );
  }

  void _openGenreSheet(
    BuildContext context, {
    required String topGenre,
    required Map<String, int> genreCounts,
    required ColorScheme scheme,
  }) {
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Top Genres',
      barrierColor: Colors.black.withValues(alpha: 0.9),
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (ctx, anim1, anim2) {
        final sortedGenres = genreCounts.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));

        return Scaffold(
          backgroundColor: Colors.transparent,
          body: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(ctx).pop(),
            child: SafeArea(
              child: Center(
                child: GestureDetector(
                  onTap: () {}, // Prevent tap inside card from dismissing
                  child: Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxWidth: 400, maxHeight: 680),
                    margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    child: M3EButton(
                      style: M3EButtonStyle.filled,
                      shape: M3EButtonShape.round,
                      decoration: M3EButtonDecoration(
                        backgroundColor: WidgetStateProperty.all(scheme.tertiaryContainer),
                        padding: EdgeInsets.zero,
                        borderRadius: 24,
                      ),
                      onPressed: () {},
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(24),
                        child: Column(
                          children: [
                            // Poster Header Banner
                            Container(
                              width: double.infinity,
                              height: 140,
                              color: scheme.tertiary,
                              child: Stack(
                                children: [
                                  Positioned(
                                    top: -10,
                                    right: -10,
                                    child: Opacity(
                                      opacity: 0.15,
                                      child: Text(
                                        '2026',
                                        style: TextStyle(
                                          fontSize: 100,
                                          fontWeight: FontWeight.w900,
                                          color: scheme.onTertiary,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(24, 20, 20, 16),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: scheme.onTertiaryContainer,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            'MY TOP GENRES',
                                            style: TextStyle(
                                              color: scheme.tertiaryContainer,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w900,
                                              letterSpacing: 1.5,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Top Genres',
                                          style: TextStyle(
                                            color: scheme.onTertiary,
                                            fontSize: 26,
                                            fontWeight: FontWeight.w900,
                                            letterSpacing: -0.8,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Positioned(
                                    top: 12,
                                    right: 12,
                                    child: IconButton(
                                      icon: Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: scheme.onTertiary.withValues(alpha: 0.2),
                                          shape: BoxShape.circle,
                                        ),
                                        child: Icon(Icons.close_rounded, color: scheme.onTertiary, size: 18),
                                      ),
                                      onPressed: () => Navigator.of(ctx).pop(),
                                    ),
                                  ),
                                ],
                              ),
                            ),

                            // Genres List
                            Expanded(
                              child: sortedGenres.isEmpty
                                  ? Center(
                                      child: Text(
                                        'Top Genre: $topGenre',
                                        style: TextStyle(color: scheme.onTertiaryContainer.withValues(alpha: 0.8), fontSize: 16, fontWeight: FontWeight.w700),
                                      ),
                                    )
                                  : ListView.builder(
                                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                                      itemCount: sortedGenres.length.clamp(0, 5),
                                      itemBuilder: (context, index) {
                                        final genre = sortedGenres[index];

                                        return Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 8),
                                          child: Row(
                                            children: [
                                              Text(
                                                '${index + 1}',
                                                style: TextStyle(
                                                  color: scheme.onTertiaryContainer,
                                                  fontSize: 22,
                                                  fontWeight: FontWeight.w900,
                                                ),
                                              ),
                                              const SizedBox(width: 18),
                                              Expanded(
                                                child: Text(
                                                  genre.key,
                                                  style: TextStyle(
                                                    color: scheme.onTertiaryContainer,
                                                    fontWeight: FontWeight.w900,
                                                    fontSize: 18,
                                                    letterSpacing: -0.3,
                                                  ),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              Text(
                                                '${genre.value} ${genre.value == 1 ? 'play' : 'plays'}',
                                                style: TextStyle(
                                                  color: scheme.onTertiaryContainer.withValues(alpha: 0.7),
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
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
          ),
        );
      },
      transitionBuilder: (ctx, anim1, anim2, child) {
        return ScaleTransition(
          scale: CurvedAnimation(parent: anim1, curve: Curves.easeOutBack),
          child: FadeTransition(opacity: anim1, child: child),
        );
      },
    );
  }

  Widget _buildSafeArtwork(
    String? artworkPath, {
    required double size,
    required IconData fallbackIcon,
    required Color fallbackBg,
    required Color fallbackIconColor,
  }) {
    final cacheDimension = (size * 2.0).toInt().clamp(64, 400);
    if (artworkPath != null && artworkPath.isNotEmpty) {
      if (artworkPath.startsWith('http://') || artworkPath.startsWith('https://')) {
        if (isValidArtwork(artworkPath)) {
          return CachedNetworkImage(
            imageUrl: artworkPath,
            width: size,
            height: size,
            fit: BoxFit.cover,
            memCacheWidth: cacheDimension,
            memCacheHeight: cacheDimension,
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
            cacheWidth: cacheDimension,
            cacheHeight: cacheDimension,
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


