import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material3_expressive_loading_indicator/material3_expressive_loading_indicator.dart';
import 'package:rxdart/rxdart.dart';
import '../services/audio_service.dart';
import 'package:provider/provider.dart';
import 'dart:ui';
import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import '../services/lyrics_service.dart';
import '../models/settings_model.dart';
import 'package:m3e_buttons/m3e_buttons.dart' hide M3EHapticFeedback;
import 'package:m3e_slider/m3e_slider.dart';
import 'voxel_play_pause_button.dart';
import 'squishy_action_button.dart';
import 'player_theme_wrapper.dart';
import 'voxel_toast.dart';

ImageProvider? _getArtworkProvider(String? artUri) {
  if (artUri == null || artUri.isEmpty) return null;
  if (artUri.startsWith('http://') || artUri.startsWith('https://')) {
    return CachedNetworkImageProvider(artUri);
  } else {
    String filePath = artUri;
    if (artUri.startsWith('file://')) {
      try {
        filePath = Uri.parse(artUri).toFilePath();
      } catch (_) {
        filePath = artUri.replaceFirst('file://', '');
      }
    }
    return FileImage(File(filePath));
  }
}

class LivePlayingLine extends StatelessWidget {
  final Color color;
  final bool isPlaying;
  final bool reverse;

  const LivePlayingLine({
    super.key,
    required this.color,
    required this.isPlaying,
    this.reverse = false,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: const Size(double.infinity, 12),
      painter: _LiveLinePainter(
        color: color,
        reverse: reverse,
      ),
    );
  }
}

class _LiveLinePainter extends CustomPainter {
  final Color color;
  final bool reverse;

  _LiveLinePainter({
    required this.color,
    required this.reverse,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final double midY = size.height / 2;
    const double barHeight = 12.0;

    final Rect rect =
        Rect.fromLTWH(0, midY - (barHeight / 2), size.width, barHeight);

    final shader = LinearGradient(
      colors: reverse
          ? [color.withValues(alpha: 0.0), color]
          : [color, color.withValues(alpha: 0.0)],
    ).createShader(rect);

    final paint = Paint()
      ..shader = shader
      ..style = PaintingStyle.fill;

    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(barHeight / 2)),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _LiveLinePainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.reverse != reverse;
  }
}

class LyricsView extends StatelessWidget {
  const LyricsView({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      height: MediaQuery.of(context).size.height * 0.5,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Lyrics',
            style: TextStyle(
              color: cs.onSurface,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: Center(
              child: Text(
                'No lyrics available',
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class FullScreenLyricsView extends StatelessWidget {
  const FullScreenLyricsView({super.key});

  @override
  Widget build(BuildContext context) {
    final audioService = context.watch<AudioPlayerService>();

    return StreamBuilder<MediaItem?>(
      stream: audioService.currentMediaStream,
      builder: (context, snapshot) {
        final metadata = snapshot.data;
        final artUri = metadata?.extras?['artUri'] ?? metadata?.artUri?.toString();
        final imageProvider = _getArtworkProvider(artUri);

        return PlayerThemeWrapper(
          artPath: artUri,
          builder: (context, cs, extractedColor) {
            return Theme(
              data: Theme.of(context).copyWith(colorScheme: cs),
              child: Scaffold(
                backgroundColor: cs.surface,
                body: GestureDetector(
                  onVerticalDragEnd: (details) {
                    if (details.primaryVelocity != null && details.primaryVelocity! > 750) {
                      Navigator.pop(context);
                    }
                  },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 1. Dynamic Background matching App Design System
                      Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              extractedColor.withValues(alpha: 0.85),
                              cs.surfaceContainerLow.withValues(alpha: 0.95),
                              cs.surface,
                            ],
                          ),
                        ),
                      ),

                      // 2. Main Content
                      SafeArea(
                        child: GestureDetector(
                          onTap: () {}, // Prevent tap from propagating to parent
                          child: Column(
                            children: [
                              _buildHeader(context, cs, extractedColor),
                              Expanded(
                                child: _buildLyricsContent(context, metadata),
                              ),
                              const SizedBox(height: 8),
                              _buildMediaControls(context, audioService, cs, extractedColor),
                              const SizedBox(height: 16),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ColorScheme cs,
    Color extractedColor,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          IconButton(
            icon: Icon(Icons.keyboard_arrow_down_rounded, color: cs.onSurface),
            onPressed: () => Navigator.pop(context),
            iconSize: 36,
          ),
          Text(
            'Lyrics',
            style: TextStyle(
              color: cs.onSurface,
              fontSize: 17,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(width: 48), // Equal balancing width for center alignment
        ],
      ),
    );
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Widget _buildMediaControls(BuildContext context, AudioPlayerService audioService, ColorScheme cs, Color extractedColor) {
    final settings = context.watch<SettingsModel>();
    
    return StreamBuilder<PlayerState>(
      stream: audioService.player.playerStateStream,
      builder: (context, snapshot) {
        final playerState = snapshot.data;
        final processingState = playerState?.processingState;
        final playing = playerState?.playing;
        final isPlaying = playing == true && processingState != ProcessingState.completed;
        
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24.0),
          child: Column(
            children: [
              // Progress Bar (exact same LIVE indicator as full-screen player)
              if (audioService.isRadioPlaying)
                Container(
                  height: 48,
                  alignment: Alignment.center,
                  child: Row(
                    children: [
                      Expanded(
                        child: LivePlayingLine(
                          color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                          isPlaying: isPlaying,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          'LIVE',
                          style: TextStyle(
                            color: cs.onSurface.withValues(alpha: 0.8),
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.5,
                          ),
                        ),
                      ),
                      Expanded(
                        child: LivePlayingLine(
                          color: cs.onSurfaceVariant.withValues(alpha: 0.35),
                          isPlaying: isPlaying,
                          reverse: true,
                        ),
                      ),
                    ],
                  ),
                )
              else
                StreamBuilder<(Duration, Duration?)>(
                  stream: Rx.combineLatest2(
                    audioService.player.positionStream,
                    audioService.player.durationStream,
                    (position, duration) => (position, duration),
                  ),
                  builder: (context, progressSnapshot) {
                    final rawPosition = progressSnapshot.data?.$1 ?? Duration.zero;
                    final rawDuration = progressSnapshot.data?.$2 ?? Duration.zero;
                    final duration = audioService.effectiveDuration(rawDuration);
                    final position =
                        audioService.displayPosition(rawPosition, rawDuration);
                    final max = duration.inMilliseconds.toDouble();
                    final value =
                        position.inMilliseconds.toDouble().clamp(0.0, max);

                    return Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8.0),
                          child: M3ESlider(
                            value: max > 0 ? value : 0.0,
                            min: 0.0,
                            max: max > 0 ? max : 1.0,
                            onChanged: (val) {
                              audioService.player.seek(
                                audioService.seekPositionFromDisplay(
                                  Duration(milliseconds: val.toInt()),
                                ),
                              );
                            },
                            decoration: M3ESliderDecoration(
                              trackHeight: 12.0,
                              thumbWidth: 4.0,
                              thumbHeight: 24.0,
                              haptic: M3EHapticFeedback.light,
                              colors: M3ESliderDefaults.colors(context).copyWith(
                                activeTrackColor: cs.primary,
                                inactiveTrackColor:
                                    cs.primary.withValues(alpha: 0.3),
                                thumbColor: cs.primary,
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                _formatDuration(position),
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                _formatDuration(duration),
                                style: TextStyle(
                                  color: cs.onSurfaceVariant,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              const SizedBox(height: 16),
              // Controls
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  VoxelPlayerControlButton(
                    child: Icon(Icons.skip_previous_rounded, color: cs.onSurface, size: 40.0),
                    onPressed: () => audioService.player.seekToPrevious(),
                    isActive: false,
                  ),
                  const SizedBox(width: 32),
                  VoxelPlayPauseButton(
                    isPlaying: isPlaying,
                    onPressed: () {
                      if (isPlaying) {
                        audioService.player.pause();
                      } else {
                        audioService.player.play();
                      }
                    },
                    isCookieEnabled: settings.cookiePlayPauseEnabled,
                    size: 72.0,
                  ),
                  const SizedBox(width: 32),
                  VoxelPlayerControlButton(
                    child: Icon(Icons.skip_next_rounded, color: cs.onSurface, size: 40.0),
                    onPressed: () => audioService.player.seekToNext(),
                    isActive: false,
                  ),
                ],
              ),
            ],
          ),
        );
      }
    );
  }

  Widget _buildLyricsContent(BuildContext context, MediaItem? metadata) {
    if (metadata == null) return const SizedBox();
    return SyncedLyricsView(metadata: metadata);
  }
}

class SyncedLyricsView extends StatefulWidget {
  final MediaItem metadata;
  const SyncedLyricsView({Key? key, required this.metadata}) : super(key: key);

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  bool _isLoading = true;
  LyricsResult? _lyricsResult;
  final ScrollController _scrollController = ScrollController();
  List<GlobalKey> _lineKeys = [];
  int _activeIndex = -1;
  bool _showSynced = true;

  Widget _buildSongInfo(
    BuildContext context,
    MediaItem? metadata, {
    bool hasSynced = false,
    bool isSyncedActive = false,
    VoidCallback? onToggleSync,
    VoidCallback? onRemoveCustom,
  }) {
    final cs = Theme.of(context).colorScheme;
    final artUri = metadata?.extras?['artUri'] ?? metadata?.artUri?.toString();
    final imageProvider = _getArtworkProvider(artUri);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 4.0),
      child: Row(
        children: [
          // Compact Album art
          Hero(
            tag: 'lyrics_art',
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.2),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
                image: imageProvider != null
                    ? DecorationImage(
                        image: imageProvider,
                        fit: BoxFit.cover,
                      )
                    : null,
              ),
              child: imageProvider == null
                  ? Icon(
                      Icons.music_note,
                      color: cs.onSurfaceVariant,
                      size: 28,
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 16),
          // Song title & artist
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  (metadata?.title ?? 'Unknown Track')
                      .replaceAll(RegExp(r'\.(mp3|m4a|wav|aac|flac)$'), ''),
                  style: TextStyle(
                    color: cs.onSurface,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    letterSpacing: -0.3,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  metadata?.artist ?? 'Unknown Artist',
                  style: TextStyle(
                    color: cs.onSurface.withOpacity(0.7),
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (onToggleSync != null) ...[
            const SizedBox(width: 2),
            IconButton(
              icon: Icon(
                isSyncedActive ? Icons.sync_rounded : Icons.text_snippet_rounded,
                color: isSyncedActive
                    ? cs.primary
                    : cs.onSurfaceVariant.withValues(alpha: 0.7),
                size: 20,
              ),
              tooltip: isSyncedActive
                  ? 'Synced Lyrics (Tap for Plain)'
                  : 'Plain Lyrics (Tap for Synced)',
              onPressed: onToggleSync,
            ),
          ],
          if (onRemoveCustom != null)
            IconButton(
              icon: Icon(
                Icons.delete_outline_rounded,
                color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                size: 20,
              ),
              tooltip: 'Remove custom lyrics',
              onPressed: onRemoveCustom,
            ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    LyricsService.customLyricsVersion.addListener(_onCustomLyricsChanged);
    _fetchLyrics();
  }

  @override
  void dispose() {
    LyricsService.customLyricsVersion.removeListener(_onCustomLyricsChanged);
    super.dispose();
  }

  void _onCustomLyricsChanged() {
    if (mounted) {
      _fetchLyrics();
    }
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.metadata.id != widget.metadata.id) {
      _fetchLyrics();
    }
  }

  bool get _isRadioPlayback {
    try {
      if (context.read<AudioPlayerService>().isRadioPlaying) return true;
    } catch (_) {}
    return widget.metadata.extras?['isRadio'] == true;
  }

  Future<void> _importCustomLyrics() async {
    try {
      // Android's MimeTypeMap doesn't recognize .lrc, so FileType.custom hides
      // .lrc files in the picker. Use FileType.any and validate here instead.
      final result = await FilePicker.pickFiles(type: FileType.any);
      final path = result?.files.single.path;
      if (path == null || path.isEmpty) return;
      final lower = path.toLowerCase();
      if (!lower.endsWith('.lrc') && !lower.endsWith('.txt')) {
        if (mounted) {
          VoxelToast.show(context, 'Please select a .lrc or .txt file');
        }
        return;
      }
      final ok = await LyricsService.setCustomLyricsFile(
        widget.metadata.id,
        path,
      );
      if (mounted) {
        VoxelToast.show(
          context,
          ok ? 'Custom lyrics imported' : 'Lyrics file is empty or unreadable',
        );
      }
    } catch (_) {
      if (mounted) {
        VoxelToast.show(context, 'Could not import lyrics file');
      }
    }
  }

  Future<void> _fetchLyrics() async {
    if (_isRadioPlayback) {
      setState(() {
        _isLoading = false;
        _lyricsResult = null;
        _activeIndex = -1;
        _lineKeys = [];
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _lyricsResult = null;
    });

    final durationStr = widget.metadata.extras?['durationMs']?.toString() ??
        widget.metadata.extras?['duration']?.toString();
    Duration? duration;
    if (durationStr != null) {
      duration = Duration(milliseconds: int.tryParse(durationStr) ?? 0);
    }

    final result = await LyricsService.fetchLyrics(
      trackName: widget.metadata.title,
      artistName: widget.metadata.artist ?? '',
      albumName: widget.metadata.album,
      duration: duration,
      filePath: widget.metadata.id,
    );

    if (mounted) {
      setState(() {
        _lyricsResult = result;
        _isLoading = false;
        _activeIndex = -1;
        if (result != null && result.syncedLyrics.isNotEmpty) {
          _lineKeys = List.generate(result.syncedLyrics.length, (_) => GlobalKey());
        } else {
          _lineKeys = [];
        }
      });
    }
  }


  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final audioService = context.watch<AudioPlayerService>();

    final bool hasSynced = _lyricsResult != null && _lyricsResult!.syncedLyrics.isNotEmpty;
    final bool isSyncedActive = hasSynced && _showSynced;

    Widget lyricsWidget;

    if (_isLoading) {
      lyricsWidget = Center(
        child: SizedBox(
          width: 44,
          height: 44,
          child: ExpressiveLoadingIndicator(color: cs.primary),
        ),
      );
    } else if (_lyricsResult == null || (_lyricsResult!.syncedLyrics.isEmpty && _lyricsResult!.plainLyrics.isEmpty)) {
      lyricsWidget = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Lyrics not available',
              style: TextStyle(
                color: cs.onSurface.withOpacity(0.7),
                fontSize: 20,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (!_isRadioPlayback) ...[
              const SizedBox(height: 18),
              SizedBox(
                width: 196,
                child: SquishyActionButton(
                  height: 46,
                  backgroundColor: cs.primaryContainer,
                  foregroundColor: cs.onPrimaryContainer,
                  icon: const Icon(Icons.upload_file_rounded, size: 19),
                  label: const Text('Import lyrics file'),
                  onTap: _importCustomLyrics,
                ),
              ),
            ],
          ],
        ),
      );
    } else {
      final String plainText = _lyricsResult!.plainLyrics.isNotEmpty
          ? _lyricsResult!.plainLyrics
          : _lyricsResult!.syncedLyrics.map((l) => l.text).join('\n');

      if (isSyncedActive) {
        final lines = _lyricsResult!.syncedLyrics;
        lyricsWidget = StreamBuilder<Duration>(
          stream: audioService.player.positionStream,
          builder: (context, snapshot) {
            final position = snapshot.data ?? Duration.zero;

            // Find active line
            int newIndex = -1;
            for (int i = 0; i < lines.length; i++) {
              if (position >= lines[i].time) {
                newIndex = i;
              } else {
                break;
              }
            }

            if (newIndex != _activeIndex && newIndex >= 0) {
              _activeIndex = newIndex;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (_activeIndex >= 0 && _activeIndex < _lineKeys.length) {
                  final keyContext = _lineKeys[_activeIndex].currentContext;
                  if (keyContext != null && keyContext.mounted) {
                    Scrollable.ensureVisible(
                      keyContext,
                      alignment: 0.35,
                      duration: const Duration(milliseconds: 600),
                      curve: Curves.easeOutCubic,
                    );
                  }
                }
              });
            }

            return ShaderMask(
              shaderCallback: (Rect bounds) {
                return LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black,
                    Colors.black,
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.02, 0.98, 1.0],
                ).createShader(bounds);
              },
              blendMode: BlendMode.dstIn,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return SingleChildScrollView(
                    controller: _scrollController,
                    padding: EdgeInsets.only(
                      top: 16.0,
                      bottom: constraints.maxHeight * 0.5 + 60,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: List.generate(lines.length, (index) {
                        final line = lines[index];
                        final isActive = index == _activeIndex;
                        final isPassed = index < _activeIndex;

                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            final settings = Provider.of<SettingsModel>(context, listen: false);
                            if (settings.hapticsEnabled && settings.hapticsOnButtonTaps) {
                              HapticFeedback.lightImpact();
                            }
                            audioService.player.seek(line.time);
                          },
                          child: Container(
                            key: _lineKeys[index],
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 12.0),
                            child: AnimatedDefaultTextStyle(
                              duration: const Duration(milliseconds: 300),
                              style: TextStyle(
                                color: isActive
                                    ? cs.onSurface
                                    : cs.onSurface.withOpacity(isPassed ? 0.2 : 0.5),
                                fontSize: 30,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.5,
                                height: 1.2,
                              ),
                              textAlign: TextAlign.start,
                              child: Text(
                                line.text,
                                maxLines: null,
                                overflow: TextOverflow.visible,
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  );
                },
              ),
            );
          },
        );
      } else {
        // Plain lyrics formatted identically to Synced lyrics lines (without auto-syncing)
        final plainLines = plainText.split('\n');

        lyricsWidget = ShaderMask(
          shaderCallback: (Rect bounds) {
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: const [0.0, 0.02, 0.98, 1.0],
            ).createShader(bounds);
          },
          blendMode: BlendMode.dstIn,
          child: LayoutBuilder(
            builder: (context, constraints) {
              return SingleChildScrollView(
                padding: EdgeInsets.only(
                  top: 16.0,
                  bottom: constraints.maxHeight * 0.5 + 60,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: plainLines.map((lineText) {
                    final text = lineText.trim();
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 32.0, vertical: 12.0),
                      child: Text(
                        text.isEmpty ? '' : text,
                        style: TextStyle(
                          color: cs.onSurface.withValues(alpha: 0.85),
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                          height: 1.2,
                        ),
                        textAlign: TextAlign.start,
                        maxLines: null,
                        overflow: TextOverflow.visible,
                      ),
                    );
                  }).toList(),
                ),
              );
            },
          ),
        );
      }
    }

    return Column(
      children: [
        _buildSongInfo(
          context,
          widget.metadata,
          hasSynced: hasSynced,
          isSyncedActive: isSyncedActive,
          onRemoveCustom: (_lyricsResult?.isCustom == true)
              ? () async {
                  await LyricsService.removeCustomLyricsFile(
                    widget.metadata.id,
                  );
                  if (mounted) {
                    VoxelToast.show(context, 'Custom lyrics removed');
                  }
                }
              : null,
          onToggleSync: () {
            if (_isLoading) return;
            if (_showSynced) {
              final hasNoLyrics = _lyricsResult == null ||
                  (_lyricsResult!.syncedLyrics.isEmpty && _lyricsResult!.plainLyrics.isEmpty);
              if (hasNoLyrics) {
                VoxelToast.show(
                  context,
                  'No lyrics',
                  icon: Icons.info_outline_rounded,
                );
                return;
              }
              setState(() => _showSynced = false);
            } else {
              if (!hasSynced) {
                VoxelToast.show(
                  context,
                  'No synced lyrics',
                  icon: Icons.timer_off_rounded,
                );
                return;
              }
              setState(() => _showSynced = true);
            }
          },
        ),
        const SizedBox(height: 8),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: KeyedSubtree(
              key: ValueKey(isSyncedActive ? 'synced' : 'plain'),
              child: lyricsWidget,
            ),
          ),
        ),
      ],
    );
  }
}
